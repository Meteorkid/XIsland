package dev.xisland.companion;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.provider.Settings;
import android.util.Log;
import android.webkit.JavascriptInterface;
import android.webkit.WebView;

import org.json.JSONObject;

/**
 * 页面 → 壳的唯一入口：{v:1, method, args} 的 JSON 信封，和 iOS 壳同一套协议。
 * 每个方法都做成幂等、可失败且不抛异常——原生壳崩掉不能把页面带崩。
 */
public class NativeBridge {

    static final String CHANNEL_ID = "xisland-companion";
    static final String EXTRA_NOTIFY_CATEGORY = "dev.xisland.companion.extra.CATEGORY";
    static final String EXTRA_NOTIFY_REQUEST_ID = "dev.xisland.companion.extra.REQUEST_ID";
    static final String EXTRA_NOTIFY_SESSION_ID = "dev.xisland.companion.extra.SESSION_ID";
    static final String EXTRA_NOTIFY_TITLE = "dev.xisland.companion.extra.TITLE";
    static final String EXTRA_NOTIFY_BODY = "dev.xisland.companion.extra.BODY";
    private static final String TAG = "XIslandShell";
    static final int REQ_NOTIFY_PERM = 4104;
    static final int SHELL_VERSION = 1;

    private final MainActivity activity;
    private final WebView web;
    private final boolean cachedHasCamera;
    private final boolean cachedHasSpeech;

    NativeBridge(MainActivity activity, WebView web) {
        this.activity = activity;
        this.web = web;
        this.cachedHasCamera = activity.getPackageManager().hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY);
        this.cachedHasSpeech = querySpeechService(activity);
        ensureChannel(activity);
    }

    /** Android 只认字符串，所以 JS 那边先 JSON.stringify 再 post。 */
    @JavascriptInterface
    public void post(String raw) {
        if (raw == null) return;
        try {
            JSONObject envelope = new JSONObject(raw);
            final String method = envelope.optString("method", "");
            JSONObject args = envelope.optJSONObject("args");
            final JSONObject finalArgs = args == null ? new JSONObject() : args;
            final String finalMethod = method;
            activity.runOnUiThread(() -> handle(finalMethod, finalArgs));
        } catch (Exception ignored) {
            // 页面发坏包时静默丢弃，避免 JS 侧异常传染
        }
    }

    private void handle(String method, JSONObject args) {
        switch (method) {
            case "ready":
                sendInfo();
                break;
            case "enableNotifications":
                enableNotifications();
                break;
            case "notify":
                notifyUser(args.optString("title", "XIsland"),
                        args.optString("body", ""),
                        args.optString("category", "system"),
                        args.optString("requestId", ""),
                        args.optString("sessionId", ""));
                break;
            case "speak":
                activity.startSpeech(args.optString("id", ""));
                break;
            case "cancelSpeech":
                activity.cancelSpeech();
                break;
            case "vibrate":
                vibrate((int) Math.max(10, Math.min(400, args.optDouble("ms", 40))));
                break;
            case "session":
                setSession(args.optString("mode", "idle"));
                break;
            case "scan":
                activity.startScan();
                break;
            case "openExternal":
                openExternally(args.optString("url", ""));
                break;
            case "log":
                if (BuildConfig.DEBUG) Log.i(TAG, "js[" + args.optString("tag", "pwa") + "]");
                break;
            case "setInsets":
                // 壳不做沉浸式，系统已让出安全区；保留协议位方便后续接管
                break;
            case "setTheme":
                activity.applyTheme(args.optBoolean("dark", false), args.optString("bg", ""));
                break;
            case "getUpdateState":
                activity.emitUpdateState();
                break;
            case "checkUpdates":
                activity.checkAppUpdates();
                break;
            case "downloadUpdate":
                activity.downloadAppUpdate();
                break;
            case "installUpdate":
                activity.installAppUpdate();
                break;
            case "setUpdatePrefs":
                activity.setAppUpdatePrefs(args);
                break;
            default:
                break;
        }
    }

    void refreshInfo() {
        sendInfo();
    }

    void notifyUpdateReady(String versionName) {
        if (MainActivity.foreground || !notificationAction().isEmpty()) return;
        Intent open = new Intent(activity, MainActivity.class);
        open.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) flags |= PendingIntent.FLAG_IMMUTABLE;
        PendingIntent tap = PendingIntent.getActivity(activity, 9401, open, flags);
        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(activity, CHANNEL_ID)
                : new Notification.Builder(activity);
        Notification notice = builder
                .setContentTitle("X Island 新版本已就绪")
                .setContentText("已下载并校验 " + versionName + "，点开即可安装并保留配对")
                .setSmallIcon(R.drawable.ic_notification)
                .setContentIntent(tap)
                .setAutoCancel(true)
                .build();
        NotificationManager nm = (NotificationManager) activity.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null) nm.notify(9401, notice);
    }

    private void sendInfo() {
        JSONObject info = new JSONObject();
        try {
            info.put("platform", "android");
            info.put("version", SHELL_VERSION);
            info.put("model", Build.MANUFACTURER + " " + Build.MODEL);
            info.put("osVersion", "Android " + Build.VERSION.RELEASE + " (API " + Build.VERSION.SDK_INT + ")");
            String action = notificationAction();
            info.put("supportsNotify", action.isEmpty());
            info.put("notificationAction", action);
            info.put("supportsSpeak", hasSpeechService());
            info.put("supportsVibrate", true);
            info.put("supportsScan", hasCamera());
            // Android 有前台服务，能真正保活；iOS 没有对应能力，会报 false
            info.put("supportsKeepAlive", true);
        } catch (Exception ignored) { }
        activity.hideSplash();
        activity.callJs("ready", info);
        activity.markPageReady();
    }

    private void notifyUser(String title, String body, String category, String requestId, String sessionId) {
        // 页面在前台时用户已经看到 toast，不再叠一条系统通知
        if (MainActivity.foreground) return;
        if (!notificationAction().isEmpty()) {
            Log.i(TAG, "notify skipped (permission denied)");
            return;
        }
        Intent open = new Intent(activity, MainActivity.class);
        open.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        open.putExtra(EXTRA_NOTIFY_CATEGORY, category == null ? "system" : category);
        open.putExtra(EXTRA_NOTIFY_TITLE, title == null ? "" : title);
        open.putExtra(EXTRA_NOTIFY_BODY, body == null ? "" : body);
        if (requestId != null && !requestId.isEmpty()) open.putExtra(EXTRA_NOTIFY_REQUEST_ID, requestId);
        if (sessionId != null && !sessionId.isEmpty()) open.putExtra(EXTRA_NOTIFY_SESSION_ID, sessionId);
        int reqCode = (requestId != null && !requestId.isEmpty())
                ? (requestId.hashCode() & 0x7fffffff)
                : (int) (System.currentTimeMillis() & 0x7fffffff);
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) flags |= PendingIntent.FLAG_IMMUTABLE;
        PendingIntent tap = PendingIntent.getActivity(activity, reqCode, open, flags);

        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(activity, CHANNEL_ID)
                : new Notification.Builder(activity);
        Notification notice = builder
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentIntent(tap)
                .setAutoCancel(true)
                .setCategory("approval".equals(category) ? Notification.CATEGORY_MESSAGE : Notification.CATEGORY_STATUS)
                .build();

        NotificationManager nm = (NotificationManager) activity.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null) nm.notify(reqCode % 100000, notice);
        vibrate("approval".equals(category) ? 70 : 35);
    }

    private void vibrate(int ms) {
        try {
            Vibrator vibrator;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                VibratorManager vm = (VibratorManager) activity.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
                vibrator = vm == null ? null : vm.getDefaultVibrator();
            } else {
                vibrator = (Vibrator) activity.getSystemService(Context.VIBRATOR_SERVICE);
            }
            if (vibrator == null || !vibrator.hasVibrator()) return;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE));
            } else {
                vibrator.vibrate(ms);
            }
        } catch (Exception ignored) { }
    }

    /** live / degraded 才值得占着前台服务；idle / error 立刻收掉。 */
    private void setSession(String mode) {
        boolean active = "live".equals(mode) || "degraded".equals(mode) || "connecting".equals(mode);
        if (active) CompanionService.start(activity);
        else CompanionService.stop(activity);
        // 正在看画面/审批时别让屏幕睡过去（iOS 壳用 isIdleTimerDisabled）
        activity.setAwake(active);
    }

    private void openExternally(String url) {
        if (url == null || url.isEmpty()) return;
        if (!url.startsWith("http://") && !url.startsWith("https://")) return;
        activity.openExternally(Uri.parse(url));
    }

    // 只在用户明确点按时请求。关闭应用通知和单独关闭提醒通道都要如实反馈。
    private String notificationAction() {
        if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(
                Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            boolean asked = activity.getPreferences(Context.MODE_PRIVATE).getBoolean("notificationAsked", false);
            return asked ? "settings" : "request";
        }
        NotificationManager manager = activity.getSystemService(NotificationManager.class);
        if (manager == null || !manager.areNotificationsEnabled()) return "settings";
        NotificationChannel channel = manager.getNotificationChannel(CHANNEL_ID);
        return channel != null && channel.getImportance() == NotificationManager.IMPORTANCE_NONE ? "settings" : "";
    }

    private void enableNotifications() {
        if (!MainActivity.foreground) return;
        switch (notificationAction()) {
            case "request":
                activity.getPreferences(Context.MODE_PRIVATE).edit().putBoolean("notificationAsked", true).apply();
                activity.requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, REQ_NOTIFY_PERM);
                break;
            case "settings":
                Intent settings = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.getPackageName());
                try {
                    activity.startActivity(settings);
                } catch (android.content.ActivityNotFoundException missing) {
                    activity.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:" + activity.getPackageName())));
                }
                break;
            default:
                sendInfo();
        }
    }

    private boolean hasCamera() {
        return cachedHasCamera;
    }

    private boolean hasSpeechService() {
        return cachedHasSpeech;
    }

    private static boolean querySpeechService(Context ctx) {
        Intent probe = new Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        probe.putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                android.speech.RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        return !ctx.getPackageManager()
                .queryIntentActivities(probe, PackageManager.MATCH_DEFAULT_ONLY).isEmpty();
    }

    static void ensureChannel(Context ctx) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm == null) return;
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return;
        NotificationChannel channel = new NotificationChannel(CHANNEL_ID, "XIsland 连接与审批",
                NotificationManager.IMPORTANCE_HIGH);
        channel.setDescription("Mac 上的审批请求与任务状态提醒");
        channel.enableVibration(true);
        nm.createNotificationChannel(channel);
    }

    void onActivityDestroyed() {
        // 页面销毁不等于连接结束，保活交给服务自己按 session 状态收
    }
}
