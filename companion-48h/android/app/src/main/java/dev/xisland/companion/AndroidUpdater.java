package dev.xisland.companion;

import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.content.pm.SigningInfo;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.ref.WeakReference;
import java.net.HttpURLConnection;
import java.net.URL;
import java.security.MessageDigest;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * 安卓 Companion 应用内自动更新管理器。
 *
 * - 启动自动检查（默认开，6 小时间隔），支持手动立即检查；
 * - Wi-Fi / 非计费网络自动下载 APK（默认开）；
 * - 四重 fail-closed 校验：HTTPS 白名单 + Ed25519 清单验签 + SHA-256 + 包名/递增 versionCode/同签名证书；
 * - 可选自动安装（默认关）：满足授权条件时使用 PackageInstaller（API 31+ setRequireUserAction=NOT_REQUIRED），
 *   ColorOS 等 ROM 仍可能弹窗确认，回落到系统确认界面且不丢失已有配对。
 */
final class AndroidUpdater {

    private static final String PREFS = "xisland_updater";
    private static final String KEY_AUTO_CHECK = "auto_check";
    private static final String KEY_AUTO_DOWNLOAD = "auto_download";
    private static final String KEY_AUTO_INSTALL = "auto_install";
    private static final String KEY_LAST_CHECKED = "last_checked_at";

    private static final ExecutorService EXEC = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static WeakReference<AndroidUpdater> activeInstance = new WeakReference<>(null);

    interface Listener {
        void onStateChanged(JSONObject state);
        void onReadyNotification(String versionName);
    }

    private final Context appContext;
    private final WeakReference<MainActivity> activityRef;
    private final Listener listener;
    private final SharedPreferences prefs;

    private String status = "idle"; // idle | checking | available | downloading | ready | installing | up_to_date | error
    private String message = "";
    private int progress = 0;
    private long lastCheckedAt = 0;
    private UpdateLogic.Manifest pendingManifest = null;
    private String pendingApkUrl = null;
    private File verifiedApkFile = null;
    private boolean waitingInstallPermission = false;
    private volatile boolean busy = false;

    AndroidUpdater(MainActivity activity, Listener listener) {
        this.appContext = activity.getApplicationContext();
        this.activityRef = new WeakReference<>(activity);
        this.listener = listener;
        this.prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        this.lastCheckedAt = prefs.getLong(KEY_LAST_CHECKED, 0);
        activeInstance = new WeakReference<>(this);
    }

    static void onInstallCallback(int statusCode, String detail) {
        AndroidUpdater instance = activeInstance.get();
        if (instance == null) return;
        MAIN.post(() -> instance.handleInstallCallback(statusCode, detail));
    }

    private void handleInstallCallback(int statusCode, String detail) {
        if (statusCode == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            status = "installing";
            message = detail.isEmpty() ? "请在系统弹窗确认更新" : detail;
        } else if (statusCode == PackageInstaller.STATUS_SUCCESS) {
            status = "up_to_date";
            message = "更新完成";
            cleanupCachedApk();
        } else {
            status = "ready";
            message = mapInstallFailure(statusCode, detail);
        }
        emit();
    }

    private static String mapInstallFailure(int code, String detail) {
        return switch (code) {
            case PackageInstaller.STATUS_FAILURE_ABORTED -> "已取消安装，可随时重新点击安装";
            case PackageInstaller.STATUS_FAILURE_CONFLICT -> "安装冲突：请确认签名与当前应用一致";
            case PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "安装包与当前设备不兼容";
            case PackageInstaller.STATUS_FAILURE_INVALID -> "安装包无效，请重新下载";
            case PackageInstaller.STATUS_FAILURE_STORAGE -> "存储空间不足，请清理后重试";
            default -> detail == null || detail.isEmpty() ? "安装未完成，请稍后重试" : "安装未完成：" + detail;
        };
    }

    boolean isAutoCheck() { return prefs.getBoolean(KEY_AUTO_CHECK, UpdateLogic.DEFAULT_AUTO_CHECK); }
    boolean isAutoDownload() { return prefs.getBoolean(KEY_AUTO_DOWNLOAD, UpdateLogic.DEFAULT_AUTO_DOWNLOAD); }
    boolean isAutoInstall() { return prefs.getBoolean(KEY_AUTO_INSTALL, UpdateLogic.DEFAULT_AUTO_INSTALL); }

    void setPrefs(JSONObject args) {
        SharedPreferences.Editor editor = prefs.edit();
        if (args.has("autoCheck")) editor.putBoolean(KEY_AUTO_CHECK, args.optBoolean("autoCheck", true));
        if (args.has("autoDownload")) editor.putBoolean(KEY_AUTO_DOWNLOAD, args.optBoolean("autoDownload", true));
        if (args.has("autoInstall")) editor.putBoolean(KEY_AUTO_INSTALL, args.optBoolean("autoInstall", false));
        editor.apply();
        emit();
        if (isAutoCheck() && "idle".equals(status)) {
            maybeAutoCheck();
        }
    }

    void maybeAutoCheck() {
        if (!UpdateLogic.shouldAutoCheck(isAutoCheck(), lastCheckedAt, System.currentTimeMillis())) return;
        checkForUpdates(true);
    }

    void onResume() {
        if (waitingInstallPermission && canInstallPackages()) {
            waitingInstallPermission = false;
            installVerifiedUpdate(true);
        }
        emit();
    }

    JSONObject snapshot() {
        JSONObject obj = new JSONObject();
        try {
            obj.put("supported", true);
            obj.put("currentVersion", BuildConfig.VERSION_NAME);
            obj.put("versionCode", BuildConfig.VERSION_CODE);
            obj.put("status", status);
            obj.put("message", message);
            obj.put("progress", progress);
            obj.put("autoCheck", isAutoCheck());
            obj.put("autoDownload", isAutoDownload());
            obj.put("autoInstall", isAutoInstall());
            obj.put("checkedAt", lastCheckedAt);
            obj.put("needsInstallPermission", !canInstallPackages());
            obj.put("hasUpdate", pendingManifest != null);
            obj.put("latestVersion", pendingManifest == null ? "" : pendingManifest.versionName);
            obj.put("latestVersionCode", pendingManifest == null ? 0 : pendingManifest.versionCode);
            obj.put("notes", pendingManifest == null ? "" : pendingManifest.notes);
            obj.put("wifi", isUnmeteredWifi());
        } catch (Exception ignored) { }
        return obj;
    }

    void emit() {
        listener.onStateChanged(snapshot());
    }

    void checkForUpdates(boolean triggeredAutomatically) {
        if (busy) return;
        busy = true;
        status = "checking";
        message = "正在检查更新…";
        progress = 0;
        emit();

        EXEC.execute(() -> {
            try {
                String customManifest = BuildConfig.UPDATE_MANIFEST_URL == null
                        ? "" : BuildConfig.UPDATE_MANIFEST_URL.trim();
                String extraHost = BuildConfig.DEBUG && !customManifest.isEmpty()
                        ? UpdateLogic.hostOf(customManifest) : "";

                String manifestUrl;
                String sigUrl = null;
                String fallbackApkUrl = null;
                String releaseTag = "";

                if (!customManifest.isEmpty()) {
                    if (!UpdateLogic.isAllowedHttpsUrl(customManifest, extraHost)) {
                        postError("测试更新清单地址必须为 HTTPS", triggeredAutomatically);
                        return;
                    }
                    manifestUrl = customManifest;
                    sigUrl = customManifest + ".sig";
                } else {
                    byte[] relBytes = downloadBytes(UpdateLogic.GITHUB_LATEST_API, 512 * 1024, "");
                    UpdateLogic.ReleaseDiscovery discovery =
                            UpdateLogic.parseGitHubRelease(UpdateLogic.utf8(relBytes), "");
                    if (discovery == null) {
                        postError("未能读取正式发行信息", triggeredAutomatically);
                        return;
                    }
                    final String discoveredTag = discovery.tagName;
                    releaseTag = discoveredTag;
                    if (!discovery.hasAndroidAssets()) {
                        markChecked();
                        MAIN.post(() -> {
                            busy = false;
                            pendingManifest = null;
                            pendingApkUrl = null;
                            status = "up_to_date";
                            message = discoveredTag.isEmpty()
                                    ? "当前暂无安卓更新包"
                                    : "当前暂无安卓更新包（GitHub 最新 " + discoveredTag + "）";
                            emit();
                        });
                        return;
                    }
                    manifestUrl = discovery.manifestUrl;
                    sigUrl = discovery.signatureUrl;
                    fallbackApkUrl = discovery.apkUrl;
                }

                byte[] manifestBytes = downloadBytes(manifestUrl, UpdateLogic.MAX_MANIFEST_BYTES, extraHost);
                String sigText = null;
                if (sigUrl != null && !sigUrl.isEmpty()) {
                    try {
                        sigText = UpdateLogic.utf8(downloadBytes(sigUrl, 4096, extraHost));
                    } catch (Exception e) {
                        if (!BuildConfig.DEBUG) {
                            postError("更新签名文件不可用，已停止更新", triggeredAutomatically);
                            return;
                        }
                    }
                } else if (!BuildConfig.DEBUG) {
                    postError("更新清单缺少签名文件，已停止更新", triggeredAutomatically);
                    return;
                }

                // Release 包强制校验 Ed25519 签名；Debug 包在提供签名时同样强制验签。
                if (!BuildConfig.DEBUG || (sigText != null && !sigText.trim().isEmpty())) {
                    boolean sigOk = UpdateLogic.verifyManifestSignature(
                            manifestBytes, sigText, BuildConfig.UPDATE_PUBLIC_KEY);
                    if (!sigOk) {
                        postError("更新清单签名验证失败，已停止更新", triggeredAutomatically);
                        return;
                    }
                }

                UpdateLogic.Manifest manifest = UpdateLogic.parseManifest(
                        UpdateLogic.utf8(manifestBytes),
                        appContext.getPackageName(),
                        BuildConfig.UPDATE_KEY_ID,
                        extraHost
                );
                if (manifest == null) {
                    postError("更新清单格式或包名不匹配", triggeredAutomatically);
                    return;
                }

                markChecked();
                if (!UpdateLogic.isNewerVersionCode(manifest.versionCode, BuildConfig.VERSION_CODE)) {
                    cleanupCachedApk();
                    MAIN.post(() -> {
                        busy = false;
                        pendingManifest = null;
                        pendingApkUrl = null;
                        status = "up_to_date";
                        message = "已是最新版本（" + BuildConfig.VERSION_NAME + "）";
                        emit();
                    });
                    return;
                }

                String apkUrl = !manifest.apkUrl.isEmpty() ? manifest.apkUrl : fallbackApkUrl;
                if (!UpdateLogic.isAllowedHttpsUrl(apkUrl, extraHost)) {
                    postError("更新包下载地址不受信任", triggeredAutomatically);
                    return;
                }

                final String finalApkUrl = apkUrl;
                MAIN.post(() -> {
                    busy = false;
                    pendingManifest = manifest;
                    pendingApkUrl = finalApkUrl;
                    boolean alreadyReady = verifiedApkFile != null && verifiedApkFile.isFile()
                            && verifiedApkFile.length() == manifest.size;
                    if (alreadyReady) {
                        status = "ready";
                        message = "新版本 " + manifest.versionName + " 已就绪，可立即安装";
                        emit();
                        if (triggeredAutomatically && isAutoInstall() && canInstallPackages() && MainActivity.foreground) {
                            installVerifiedUpdate(true);
                        }
                        return;
                    }
                    status = "available";
                    message = isAutoDownload() && !isUnmeteredWifi()
                            ? "发现新版本 " + manifest.versionName + "（Wi-Fi 下自动下载，或点击下载）"
                            : "发现新版本 " + manifest.versionName;
                    emit();
                    if (isAutoDownload() && isUnmeteredWifi()) {
                        downloadUpdate(triggeredAutomatically);
                    }
                });
            } catch (Exception e) {
                postError("检查更新失败，请检查网络后重试", triggeredAutomatically);
            }
        });
    }

    void downloadUpdate(boolean fromAuto) {
        final UpdateLogic.Manifest manifest = pendingManifest;
        final String apkUrl = pendingApkUrl;
        if (busy || manifest == null || apkUrl == null) return;

        busy = true;
        status = "downloading";
        progress = 0;
        message = "正在下载 " + manifest.versionName + "…";
        emit();

        String customManifest = BuildConfig.UPDATE_MANIFEST_URL == null
                ? "" : BuildConfig.UPDATE_MANIFEST_URL.trim();
        String extraHost = BuildConfig.DEBUG && !customManifest.isEmpty()
                ? UpdateLogic.hostOf(customManifest) : "";

        EXEC.execute(() -> {
            File updateDir = new File(appContext.getCacheDir(), "updates");
            if (!updateDir.exists()) updateDir.mkdirs();
            File tmp = new File(updateDir, manifest.apkName + ".part");
            File target = new File(updateDir, manifest.apkName);
            try {
                downloadToFile(apkUrl, tmp, manifest.size, extraHost);
                if (tmp.length() != manifest.size) {
                    throw new SecurityException("size mismatch");
                }
                String actualSha = fileSha256(tmp);
                if (!manifest.sha256.equalsIgnoreCase(actualSha)) {
                    throw new SecurityException("sha256 mismatch");
                }
                if (!verifyArchiveCompatibility(tmp, manifest.versionCode)) {
                    throw new SecurityException("apk verification failed");
                }
                if (target.exists()) target.delete();
                if (!tmp.renameTo(target)) {
                    throw new IllegalStateException("rename failed");
                }
                MAIN.post(() -> {
                    busy = false;
                    verifiedApkFile = target;
                    progress = 100;
                    status = "ready";
                    message = "新版本 " + manifest.versionName + " 已校验完成，点击安装（保留配对）";
                    emit();
                    listener.onReadyNotification(manifest.versionName);
                    if (isAutoInstall() && canInstallPackages() && MainActivity.foreground) {
                        installVerifiedUpdate(true);
                    } else if (!fromAuto && !canInstallPackages()) {
                        message = "已校验完成，请先允许「安装未知应用」权限";
                        emit();
                    }
                });
            } catch (SecurityException sec) {
                tmp.delete();
                postError("更新包校验未通过（签名/摘要/版本不符），已丢弃", false);
            } catch (Exception e) {
                tmp.delete();
                postError("下载更新包失败，请稍后重试", false);
            }
        });
    }

    void installVerifiedUpdate(boolean fromAuto) {
        if (verifiedApkFile == null || !verifiedApkFile.isFile() || pendingManifest == null) {
            if (pendingManifest != null) {
                downloadUpdate(fromAuto);
            } else {
                checkForUpdates(false);
            }
            return;
        }
        if (!canInstallPackages()) {
            waitingInstallPermission = true;
            status = "ready";
            message = "请开启「允许来自此来源的应用」，返回后自动继续安装";
            emit();
            openInstallPermissionSettings();
            return;
        }
        status = "installing";
        message = "正在提交系统安装…";
        emit();

        final File apk = verifiedApkFile;
        EXEC.execute(() -> {
            PackageInstaller installer = appContext.getPackageManager().getPackageInstaller();
            PackageInstaller.SessionParams params =
                    new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
            params.setAppPackageName(appContext.getPackageName());
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED);
            }
            try {
                int sessionId = installer.createSession(params);
                try (PackageInstaller.Session session = installer.openSession(sessionId);
                     OutputStream out = session.openWrite("base.apk", 0, apk.length());
                     InputStream in = new FileInputStream(apk)) {
                    byte[] buf = new byte[16 * 1024];
                    int read;
                    while ((read = in.read(buf)) != -1) {
                        out.write(buf, 0, read);
                    }
                    session.fsync(out);
                    Intent callback = new Intent(appContext, UpdateInstallReceiver.class);
                    callback.setAction(UpdateInstallReceiver.ACTION_INSTALL_RESULT);
                    int flags = PendingIntent.FLAG_UPDATE_CURRENT;
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags |= PendingIntent.FLAG_MUTABLE;
                    PendingIntent pi = PendingIntent.getBroadcast(appContext, sessionId, callback, flags);
                    session.commit(pi.getIntentSender());
                }
            } catch (Exception e) {
                MAIN.post(() -> {
                    status = "ready";
                    message = "启动安装器失败，请稍后重试或确认系统授权";
                    emit();
                });
            }
        });
    }

    private boolean canInstallPackages() {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.O
                || appContext.getPackageManager().canRequestPackageInstalls();
    }

    private void openInstallPermissionSettings() {
        MainActivity activity = activityRef.get();
        if (activity == null) return;
        try {
            Intent intent = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:" + appContext.getPackageName()));
            activity.startActivity(intent);
        } catch (Exception ignored) { }
    }

    private boolean isUnmeteredWifi() {
        ConnectivityManager cm = appContext.getSystemService(ConnectivityManager.class);
        if (cm == null) return false;
        Network network = cm.getActiveNetwork();
        if (network == null) return false;
        NetworkCapabilities caps = cm.getNetworkCapabilities(network);
        if (caps == null) return false;
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                || caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
    }

    @SuppressWarnings("deprecation")
    private boolean verifyArchiveCompatibility(File apkFile, long expectedVersionCode) {
        PackageManager pm = appContext.getPackageManager();
        int flags = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? PackageManager.GET_SIGNING_CERTIFICATES
                : PackageManager.GET_SIGNATURES;
        PackageInfo archive = pm.getPackageArchiveInfo(apkFile.getAbsolutePath(), flags);
        if (archive == null) return false;
        if (!appContext.getPackageName().equals(archive.packageName)) return false;

        long archiveCode = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? archive.getLongVersionCode()
                : archive.versionCode;
        if (!UpdateLogic.isNewerVersionCode(archiveCode, BuildConfig.VERSION_CODE)) return false;
        if (archiveCode != expectedVersionCode) return false;

        try {
            PackageInfo installed = pm.getPackageInfo(appContext.getPackageName(), flags);
            Set<String> installedCerts = certDigests(installed);
            Set<String> archiveCerts = certDigests(archive);
            return !installedCerts.isEmpty() && installedCerts.equals(archiveCerts);
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    @SuppressWarnings("deprecation")
    private static Set<String> certDigests(PackageInfo info) {
        Set<String> set = new HashSet<>();
        Signature[] sigs;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            SigningInfo si = info.signingInfo;
            if (si == null) return set;
            sigs = si.hasMultipleSigners() ? si.getApkContentsSigners() : si.getSigningCertificateHistory();
        } else {
            sigs = info.signatures;
        }
        if (sigs == null) return set;
        for (Signature sig : sigs) {
            String hex = UpdateLogic.sha256Hex(sig.toByteArray());
            if (!hex.isEmpty()) set.add(hex);
        }
        return set;
    }

    private byte[] downloadBytes(String rawUrl, long maxBytes, String extraHost) throws Exception {
        HttpURLConnection conn = openSafeConnection(rawUrl, extraHost);
        try (InputStream in = new BufferedInputStream(conn.getInputStream());
             ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buf = new byte[8192];
            int read;
            long total = 0;
            while ((read = in.read(buf)) != -1) {
                total += read;
                if (total > maxBytes) throw new SecurityException("response too large");
                out.write(buf, 0, read);
            }
            return out.toByteArray();
        } finally {
            conn.disconnect();
        }
    }

    private void downloadToFile(String rawUrl, File dest, long expectedSize, String extraHost) throws Exception {
        HttpURLConnection conn = openSafeConnection(rawUrl, extraHost);
        int lastPercent = -1;
        try (InputStream in = new BufferedInputStream(conn.getInputStream());
             FileOutputStream out = new FileOutputStream(dest)) {
            byte[] buf = new byte[16 * 1024];
            int read;
            long total = 0;
            while ((read = in.read(buf)) != -1) {
                total += read;
                if (total > expectedSize) throw new SecurityException("download exceeds manifest size");
                out.write(buf, 0, read);
                int pct = expectedSize > 0 ? (int) ((total * 100) / expectedSize) : 0;
                if (pct != lastPercent) {
                    lastPercent = pct;
                    final int p = pct;
                    MAIN.post(() -> {
                        progress = p;
                        emit();
                    });
                }
            }
        } finally {
            conn.disconnect();
        }
    }

    private static HttpURLConnection openSafeConnection(String rawUrl, String extraHost) throws Exception {
        String current = rawUrl;
        for (int hops = 0; hops < 5; hops++) {
            if (!UpdateLogic.isAllowedHttpsUrl(current, extraHost)) {
                throw new SecurityException("disallowed URL");
            }
            HttpURLConnection conn = (HttpURLConnection) new URL(current).openConnection();
            conn.setInstanceFollowRedirects(false);
            conn.setConnectTimeout(10_000);
            conn.setReadTimeout(25_000);
            conn.setRequestProperty("User-Agent", "XIslandCompanion-Android/" + BuildConfig.VERSION_NAME);
            int code = conn.getResponseCode();
            if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                String location = conn.getHeaderField("Location");
                conn.disconnect();
                if (location == null || location.isEmpty()) throw new SecurityException("empty redirect");
                current = new URL(new URL(current), location).toString();
                continue;
            }
            if (code < 200 || code >= 300) {
                conn.disconnect();
                throw new IllegalStateException("HTTP " + code);
            }
            return conn;
        }
        throw new SecurityException("too many redirects");
    }

    private static String fileSha256(File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new BufferedInputStream(new FileInputStream(file))) {
            byte[] buf = new byte[16 * 1024];
            int read;
            while ((read = in.read(buf)) != -1) {
                digest.update(buf, 0, read);
            }
        }
        return UpdateLogic.toHex(digest.digest());
    }

    private void markChecked() {
        lastCheckedAt = System.currentTimeMillis();
        prefs.edit().putLong(KEY_LAST_CHECKED, lastCheckedAt).apply();
    }

    private void cleanupCachedApk() {
        if (verifiedApkFile != null && verifiedApkFile.exists()) {
            verifiedApkFile.delete();
        }
        verifiedApkFile = null;
    }

    private void postError(String text, boolean silent) {
        MAIN.post(() -> {
            busy = false;
            status = silent ? "idle" : "error";
            message = text;
            emit();
        });
    }
}
