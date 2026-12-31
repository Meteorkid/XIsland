package dev.xisland.companion;

import org.json.JSONArray;
import org.json.JSONObject;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Base64;
import java.util.Locale;
import java.util.Set;

/**
 * 安卓端自动更新纯逻辑（无 Android Context 依赖，供 JUnit 单测覆盖）。
 */
final class UpdateLogic {

    static final String GITHUB_LATEST_API = "https://api.github.com/repos/Meteorkid/XIsland/releases/latest";
    static final String MANIFEST_ASSET_NAME = "XIsland-Companion-Android.manifest.json";
    static final String SIGNATURE_ASSET_NAME = "XIsland-Companion-Android.manifest.sig";
    static final long MAX_MANIFEST_BYTES = 64 * 1024;
    static final long MAX_APK_BYTES = 128L * 1024 * 1024;
    static final long AUTO_CHECK_INTERVAL_MS = 6L * 60 * 60 * 1000;

    static final boolean DEFAULT_AUTO_CHECK = true;
    static final boolean DEFAULT_AUTO_DOWNLOAD = true;
    static final boolean DEFAULT_AUTO_INSTALL = false;

    private static final Set<String> ALLOWED_HOSTS = Set.of(
            "api.github.com",
            "github.com",
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com"
    );

    private UpdateLogic() { }

    static final class Manifest {
        final int schema;
        final String packageName;
        final long versionCode;
        final String versionName;
        final String apkName;
        final String sha256;
        final long size;
        final String keyId;
        final String apkUrl;
        final String notes;

        Manifest(int schema, String packageName, long versionCode, String versionName,
                 String apkName, String sha256, long size, String keyId, String apkUrl, String notes) {
            this.schema = schema;
            this.packageName = packageName;
            this.versionCode = versionCode;
            this.versionName = versionName;
            this.apkName = apkName;
            this.sha256 = sha256;
            this.size = size;
            this.keyId = keyId;
            this.apkUrl = apkUrl;
            this.notes = notes;
        }
    }

    static final class ReleaseDiscovery {
        final String tagName;
        final String manifestUrl;
        final String signatureUrl;
        final String apkUrl;

        ReleaseDiscovery(String tagName, String manifestUrl, String signatureUrl, String apkUrl) {
            this.tagName = tagName;
            this.manifestUrl = manifestUrl;
            this.signatureUrl = signatureUrl;
            this.apkUrl = apkUrl;
        }

        boolean hasAndroidAssets() {
            return manifestUrl != null && !manifestUrl.isEmpty();
        }
    }

    static boolean isAllowedHttpsUrl(String rawUrl, String extraAllowedHost) {
        if (rawUrl == null || rawUrl.isEmpty()) return false;
        try {
            URI uri = URI.create(rawUrl);
            if (!"https".equalsIgnoreCase(uri.getScheme())) return false;
            if (uri.getRawUserInfo() != null) return false;
            if (uri.getPort() != -1 && uri.getPort() != 443) return false;
            String host = uri.getHost();
            if (host == null) return false;
            String lower = host.toLowerCase(Locale.ROOT);
            if (ALLOWED_HOSTS.contains(lower)) return true;
            return extraAllowedHost != null && !extraAllowedHost.isEmpty()
                    && lower.equals(extraAllowedHost.toLowerCase(Locale.ROOT));
        } catch (Exception e) {
            return false;
        }
    }

    static String hostOf(String rawUrl) {
        try {
            String host = URI.create(rawUrl).getHost();
            return host == null ? "" : host.toLowerCase(Locale.ROOT);
        } catch (Exception e) {
            return "";
        }
    }

    static ReleaseDiscovery parseGitHubRelease(String json, String extraAllowedHost) {
        try {
            JSONObject obj = new JSONObject(json);
            if (obj.optBoolean("draft", false) || obj.optBoolean("prerelease", false)) {
                return null;
            }
            String tag = obj.optString("tag_name", "").trim();
            String manifestUrl = null;
            String signatureUrl = null;
            String apkUrl = null;
            JSONArray assets = obj.optJSONArray("assets");
            if (assets != null) {
                for (int i = 0; i < assets.length(); i++) {
                    JSONObject asset = assets.optJSONObject(i);
                    if (asset == null) continue;
                    String name = asset.optString("name", "");
                    String url = asset.optString("browser_download_url", "");
                    if (!isAllowedHttpsUrl(url, extraAllowedHost)) continue;
                    if (MANIFEST_ASSET_NAME.equalsIgnoreCase(name)) {
                        manifestUrl = url;
                    } else if (SIGNATURE_ASSET_NAME.equalsIgnoreCase(name)) {
                        signatureUrl = url;
                    } else if (name.toLowerCase(Locale.ROOT).endsWith(".apk") && apkUrl == null) {
                        apkUrl = url;
                    }
                }
            }
            return new ReleaseDiscovery(tag, manifestUrl, signatureUrl, apkUrl);
        } catch (Exception e) {
            return null;
        }
    }

    static Manifest parseManifest(String json, String expectedPackage, String expectedKeyId, String extraAllowedHost) {
        try {
            JSONObject obj = new JSONObject(json);
            int schema = obj.optInt("schema", -1);
            String pkg = obj.optString("package", "").trim();
            long versionCode = obj.optLong("versionCode", -1);
            String versionName = obj.optString("versionName", "").trim();
            String apkName = obj.optString("apk", "").trim();
            String sha256 = obj.optString("sha256", "").trim().toLowerCase(Locale.ROOT);
            long size = obj.optLong("size", -1);
            String keyId = obj.optString("key_id", "").trim();
            String apkUrl = obj.optString("apkUrl", "").trim();
            String notes = obj.optString("notes", "").trim();

            if (schema != 1) return null;
            if (expectedPackage != null && !expectedPackage.equals(pkg)) return null;
            if (versionCode <= 0 || versionName.isEmpty() || apkName.isEmpty()) return null;
            if (!apkName.endsWith(".apk") || apkName.contains("/") || apkName.contains("..")) return null;
            if (!sha256.matches("^[0-9a-f]{64}$")) return null;
            if (size <= 0 || size > MAX_APK_BYTES) return null;
            if (expectedKeyId != null && !expectedKeyId.isEmpty() && !expectedKeyId.equals(keyId)) return null;
            if (!apkUrl.isEmpty() && !isAllowedHttpsUrl(apkUrl, extraAllowedHost)) return null;
            return new Manifest(schema, pkg, versionCode, versionName, apkName, sha256, size, keyId, apkUrl, notes);
        } catch (Exception e) {
            return null;
        }
    }

    static boolean verifyManifestSignature(byte[] manifestBytes, String signatureBase64, String publicKeyBase64) {
        if (manifestBytes == null || signatureBase64 == null || publicKeyBase64 == null) return false;
        String sigTrim = signatureBase64.trim();
        String keyTrim = publicKeyBase64.trim();
        if (sigTrim.isEmpty() || keyTrim.isEmpty()) return false;
        try {
            byte[] sig = Base64.getDecoder().decode(sigTrim);
            byte[] pub = Base64.getDecoder().decode(keyTrim);
            return Ed25519Verifier.verify(manifestBytes, sig, pub);
        } catch (IllegalArgumentException e) {
            return false;
        }
    }

    static boolean isNewerVersionCode(long remoteCode, long localCode) {
        return remoteCode > localCode && remoteCode > 0;
    }

    static String sha256Hex(byte[] bytes) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] hash = digest.digest(bytes == null ? new byte[0] : bytes);
            return toHex(hash);
        } catch (Exception e) {
            return "";
        }
    }

    static String toHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(Character.forDigit((b >> 4) & 0xf, 16));
            sb.append(Character.forDigit(b & 0xf, 16));
        }
        return sb.toString();
    }

    static boolean shouldAutoCheck(boolean enabled, long lastCheckedAtMs, long nowMs) {
        if (!enabled) return false;
        if (lastCheckedAtMs <= 0) return true;
        return (nowMs - lastCheckedAtMs) >= AUTO_CHECK_INTERVAL_MS;
    }

    static String utf8(byte[] data) {
        return new String(data, StandardCharsets.UTF_8);
    }
}
