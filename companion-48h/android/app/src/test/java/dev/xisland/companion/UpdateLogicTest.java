package dev.xisland.companion;

import org.junit.Test;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

public class UpdateLogicTest {

    private static byte[] hex(String s) {
        int len = s.length();
        byte[] out = new byte[len / 2];
        for (int i = 0; i < len; i += 2) {
            out[i / 2] = (byte) Integer.parseInt(s.substring(i, i + 2), 16);
        }
        return out;
    }

    @Test
    public void ed25519VerifiesRfc8032Vector1AndRejectsTampering() {
        // RFC 8032 Section 7.1 TEST 1 (empty message)
        byte[] pub = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
        byte[] sig = hex(
                "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
                        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b");
        assertTrue(Ed25519Verifier.verify(new byte[0], sig, pub));
        assertFalse(Ed25519Verifier.verify(new byte[]{1}, sig, pub));
    }

    @Test
    public void ed25519CrossVerifiesSwiftSignedXIslandManifestIfPresent() throws Exception {
        Path repoRoot = Path.of("../../../").toAbsolutePath().normalize();
        Path pubPath = repoRoot.resolve("Config/UpdateSigningPublicKey.txt");
        Path manifestPath = repoRoot.resolve(".build/XIsland-3.1.1.manifest.json");
        Path sigPath = repoRoot.resolve(".build/XIsland-3.1.1.manifest.sig");
        if (!Files.isRegularFile(manifestPath) || !Files.isRegularFile(sigPath)) {
            return;
        }
        String pubB64 = new String(Files.readAllBytes(pubPath), StandardCharsets.UTF_8).trim();
        String sigB64 = new String(Files.readAllBytes(sigPath), StandardCharsets.UTF_8).trim();
        byte[] manifestBytes = Files.readAllBytes(manifestPath);
        assertTrue(UpdateLogic.verifyManifestSignature(manifestBytes, sigB64, pubB64));
        byte[] tampered = manifestBytes.clone();
        tampered[0] ^= 0x01;
        assertFalse(UpdateLogic.verifyManifestSignature(tampered, sigB64, pubB64));
    }

    @Test
    public void urlAllowlistRejectsHttpAndUntrustedHosts() {
        assertTrue(UpdateLogic.isAllowedHttpsUrl("https://api.github.com/repos/Meteorkid/XIsland/releases/latest", ""));
        assertTrue(UpdateLogic.isAllowedHttpsUrl("https://objects.githubusercontent.com/path/app.apk", ""));
        assertFalse(UpdateLogic.isAllowedHttpsUrl("http://github.com/Meteorkid/XIsland/app.apk", ""));
        assertFalse(UpdateLogic.isAllowedHttpsUrl("https://evil.example.com/app.apk", ""));
        assertFalse(UpdateLogic.isAllowedHttpsUrl("https://user:pass@github.com/app.apk", ""));
        assertTrue(UpdateLogic.isAllowedHttpsUrl("https://updates.example.com/m.json", "updates.example.com"));
    }

    @Test
    public void parseGitHubReleaseHandlesMacOnlyReleaseGracefully() {
        String json = """
                {
                  "tag_name": "v3.1.1",
                  "draft": false,
                  "prerelease": false,
                  "assets": [
                    {"name": "XIsland-3.1.1.dmg", "browser_download_url": "https://github.com/Meteorkid/XIsland/releases/download/v3.1.1/XIsland-3.1.1.dmg"}
                  ]
                }
                """;
        UpdateLogic.ReleaseDiscovery d = UpdateLogic.parseGitHubRelease(json, "");
        assertNotNull(d);
        assertEquals("v3.1.1", d.tagName);
        assertFalse(d.hasAndroidAssets());
    }

    @Test
    public void parseManifestValidatesFieldsAndRejectsTraversal() {
        String ok = """
                {
                  "schema": 1,
                  "package": "dev.xisland.companion.debug",
                  "versionCode": 8,
                  "versionName": "1.0.0-debug.7",
                  "apk": "XIsland-Companion-1.0.0-debug.7.apk",
                  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                  "size": 2800000,
                  "key_id": "xisland-update-2026-11",
                  "notes": "Auto update support"
                }
                """;
        UpdateLogic.Manifest m = UpdateLogic.parseManifest(ok, "dev.xisland.companion.debug", "xisland-update-2026-11", "");
        assertNotNull(m);
        assertEquals(8, m.versionCode);
        assertTrue(UpdateLogic.isNewerVersionCode(m.versionCode, 7));
        assertFalse(UpdateLogic.isNewerVersionCode(7, 7));
        assertNull(UpdateLogic.parseManifest(ok, "dev.xisland.companion", "xisland-update-2026-11", ""));

        String bad = ok.replace("XIsland-Companion-1.0.0-debug.7.apk", "../evil.apk");
        assertNull(UpdateLogic.parseManifest(bad, "dev.xisland.companion.debug", "xisland-update-2026-11", ""));
    }

    @Test
    public void defaultPrefsAndAutoCheckInterval() {
        assertTrue(UpdateLogic.DEFAULT_AUTO_CHECK);
        assertTrue(UpdateLogic.DEFAULT_AUTO_DOWNLOAD);
        assertFalse(UpdateLogic.DEFAULT_AUTO_INSTALL);
        assertTrue(UpdateLogic.shouldAutoCheck(true, 0, 1000));
        assertFalse(UpdateLogic.shouldAutoCheck(false, 0, 1000));
        assertFalse(UpdateLogic.shouldAutoCheck(true, 1000, 1000 + 60_000));
        assertTrue(UpdateLogic.shouldAutoCheck(true, 1000, 1000 + UpdateLogic.AUTO_CHECK_INTERVAL_MS));
    }
}
