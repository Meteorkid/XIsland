#!/usr/bin/env python3
"""发布后检查器的离线回归，不访问网站、不安装应用。"""

from __future__ import annotations

import hashlib
import io
import json
import plistlib
import subprocess
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

import verify_published_release as verify

VERSION = "9.8.7"
NAME = f"XIsland-{VERSION}.dmg"
DMG = b"test" + b"koly" + bytes(508)
SHA = hashlib.sha256(DMG).hexdigest()
CASK = '''cask "x-island" do
  version "9.8.7"
  sha256 "DIGEST"
  url "https://github.com/Meteorkid/XIsland/releases/download/v#{version}/XIsland-#{version}.dmg",
  app "X Island.app"
end'''.replace("DIGEST", SHA)
ANCHOR = '<a href="/api/download/xisland?file=dmg"><b>DMG</b><span>9.8.7 · SHA-256 ' + SHA[:12] + '…</span></a>'


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        self.files = {
            NAME: DMG,
            f"XIsland-{VERSION}.manifest.json": json.dumps({
                "version": VERSION, "dmg": NAME, "key_id": verify.KEY_ID,
                "schema": 1, "sha256": SHA,
            }).encode(),
            f"XIsland-{VERSION}.manifest.sig": b"fixture",
        }
        self.release = {
            "tag_name": "v" + VERSION, "draft": False, "prerelease": False,
            "published_at": "2026-12-01T00:00:00Z", "body": f"{NAME} SHA256: {SHA}",
            "assets": [
                {"name": name, "state": "uploaded", "size": len(data),
                 "browser_download_url": verify.asset_url(VERSION, name),
                 "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
                for name, data in self.files.items()
            ],
        }

    def test_release_requires_exact_stable_tag_and_one_matching_asset(self):
        verify.release_files(self.release, VERSION)
        for changes in [{"tag_name": "v9.8.6"}, {"prerelease": True}, {"draft": True},
                        {"published_at": None}, {"assets": []}, {"body": NAME + " SHA256: " + "0" * 64},
                        {"assets": self.release["assets"] * 2}]:
            with self.assertRaises(verify.CheckError):
                verify.release_files({**self.release, **changes}, VERSION)
        self.release["assets"][0]["browser_download_url"] = "https://example.com/" + NAME
        with self.assertRaises(verify.CheckError):
            verify.release_files(self.release, VERSION)

    def test_cask_pins_version_checksum_and_exact_download(self):
        self.assertEqual(verify.cask_url(CASK, VERSION, SHA), verify.asset_url(VERSION, NAME))
        for bad in [CASK.replace(VERSION, "1.2.3"), CASK.replace(SHA, "1" * 64),
                    CASK.replace("Meteorkid", "Other"), CASK.replace("#{version}.dmg", "old.dmg"),
                    CASK + '\nversion "1.0.0"', CASK.replace('url "', 'url "https://mirror.invalid/')]:
            with self.assertRaises(verify.CheckError):
                verify.cask_url(bad, VERSION, SHA)

    def test_version_and_digest_must_be_in_download_link(self):
        self.assertEqual(verify.store_button(ANCHOR, VERSION, SHA), verify.DOWNLOAD)
        english = ANCHOR.replace("<b>DMG</b>", "Enter an activation code to continue.")
        self.assertEqual(verify.store_button(english, VERSION, SHA), verify.DOWNLOAD)
        for bad in [ANCHOR.replace(VERSION, "1.2.3"), ANCHOR.replace("file=dmg", "file=wrong"),
                    ANCHOR.replace('href="/api/', 'href="api/'),
                    ANCHOR.replace(SHA[:12], "0" * 12), ANCHOR.replace("/api", "https://other.example/api"),
                    ANCHOR.replace(VERSION, "19.8.7"), ANCHOR.replace(VERSION, "1.9.8.7"),
                    "", ANCHOR + ANCHOR.replace(VERSION, "1.2.3")]:
            with self.assertRaises(verify.CheckError):
                verify.store_button(f"新闻 {VERSION} {SHA[:12]}" + bad, VERSION, SHA)

    def test_byte_count_checksum_and_disk_image_trailer(self):
        verify.check_dmg(DMG, len(DMG), SHA)
        bad = bytes(len(DMG))
        for args in [(DMG, 1, SHA), (DMG, len(DMG), "0" * 64),
                     (bad, len(bad), hashlib.sha256(bad).hexdigest())]:
            with self.assertRaises(verify.CheckError):
                verify.check_dmg(*args)

    def test_only_expected_https_redirects(self):
        target = "https://assets.example.r2.cloudflarestorage.com/releases/xisland/9.8.7/" + NAME
        verify.check_redirect(verify.DOWNLOAD, target + "?signature=hidden", VERSION)
        for bad in ["http://" + target[8:], target.replace("9.8.7/", "1.0.0/"),
                    target.replace(".com/", ".com.invalid/"), target.replace("assets.", "user@assets.")]:
            with self.assertRaises(verify.CheckError) as error:
                verify.check_redirect(verify.DOWNLOAD, bad + "?signature=secret", VERSION)
            self.assertNotIn("secret", str(error.exception))

    def test_manifest_is_bound_to_key_version_and_file(self):
        original = json.loads(self.files[f"XIsland-{VERSION}.manifest.json"])
        for key, value in [("key_id", "other"), ("version", "1.0.0"), ("dmg", "other.dmg"),
                           ("sha256", "0" * 64), ("schema", 2)]:
            with self.assertRaises(verify.CheckError):
                verify.check_manifest(json.dumps({**original, key: value}).encode(), VERSION, SHA)

    def test_rate_limit_fallback_only_accesses_release_metadata(self):
        client = Mock()
        client.open.side_effect = HTTPError(verify.LATEST, 403, "Forbidden", {"X-RateLimit-Remaining": "0"}, io.BytesIO())
        with patch.object(verify, "build_opener", return_value=client), patch.object(verify.subprocess, "run") as run:
            run.return_value = subprocess.CompletedProcess([], 0, stdout=b'{"tag_name":"v9.8.7"}')
            fetch = verify.fetcher(VERSION)
            self.assertEqual(json.loads(fetch(verify.LATEST, 1024))["tag_name"], "v9.8.7")
            with self.assertRaises(verify.CheckError):
                fetch(verify.DOWNLOAD, 1024)
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][-1], "repos/Meteorkid/XIsland/releases/latest")

    def test_invalid_signature_prevents_any_disk_image_handling(self):
        def fetch(url, limit):
            if url == verify.LATEST:
                return json.dumps(self.release).encode()
            name = url.rsplit("/", 1)[-1]
            self.assertNotEqual(name, NAME)
            return self.files[name]

        with patch.object(verify.subprocess, "run", return_value=subprocess.CompletedProcess([], 1)):
            with self.assertRaisesRegex(verify.CheckError, "Ed25519"):
                verify.audit(VERSION, fetch)

    def test_reject_wrong_bundle_version_or_signer_and_detach_image(self):
        for version, error in [("0.1.0", "身份或版本"), (VERSION, "签名证书")]:
            calls = []

            def command(args, **kwargs):
                calls.append(list(args[:2]))
                if args[1] == "attach":
                    dest = Path(args[-2]) / "X Island.app/Contents/Info.plist"
                    dest.parent.mkdir(parents=True)
                    dest.write_bytes(plistlib.dumps({
                        "CFBundleIdentifier": "dev.xisland.app",
                        "CFBundleShortVersionString": VERSION, "CFBundleVersion": version,
                        "XIslandUpdateKeyID": verify.KEY_ID,
                        "XIslandUpdatePublicKey": verify.PUBLIC_KEY.read_text().strip(),
                    }))
                return subprocess.CompletedProcess(args, 0)

            with self.subTest(version=version), patch.object(verify.subprocess, "run", side_effect=command), \
                    patch.object(verify, "verify_certificates", side_effect=ValueError("wrong certificate")) as signer:
                with self.assertRaisesRegex(verify.CheckError, error):
                    verify.check_bundle(DMG, VERSION)
                self.assertEqual(signer.call_count, int(version == VERSION))
                self.assertEqual(calls[-1], ["hdiutil", "detach"])
                self.assertIn(["codesign", "--verify"], calls)

    def fixture(self, url, limit):
        if url == verify.LATEST:
            return json.dumps(self.release).encode()
        if url.startswith(verify.RAW):
            return (VERSION if url.endswith("/VERSION") else CASK).encode()
        if url == verify.DOWNLOAD:
            return DMG
        if url.startswith(verify.STORE):
            return ANCHOR.encode()
        return self.files[url.rsplit("/", 1)[-1]]

    def test_bundle_failure_rejects_all_identical_copies_before_saving(self):
        with ExitStack() as stack:
            tmp = Path(stack.enter_context(tempfile.TemporaryDirectory()))
            stack.enter_context(patch.object(verify, "check_signature"))
            stack.enter_context(patch.object(verify, "check_bundle", side_effect=verify.CheckError("bundle rejected")))
            with self.assertRaisesRegex(verify.CheckError, "bundle rejected"):
                verify.audit(VERSION, self.fixture, tmp)
            self.assertEqual(list(tmp.iterdir()), [])

    def test_every_route_fetches_bytes_and_failures_do_not_mask_other_routes(self):
        calls = []
        def fetch(url, limit):
            calls.append(url)
            if url == verify.DOWNLOAD and calls.count(url) == 2:
                return bytes(len(DMG))
            return self.fixture(url, limit)

        with patch.object(verify, "check_signature") as check, \
                patch.object(verify, "check_bundle") as bundle, tempfile.TemporaryDirectory() as tmp:
            report = verify.audit(VERSION, fetch, Path(tmp))
            check.assert_called_once()
            bundle.assert_called_once_with(DMG, VERSION)
            self.assertTrue(report["errors"])
            self.assertEqual(calls.count(verify.DOWNLOAD), 2)
            self.assertGreaterEqual(calls.count(verify.asset_url(VERSION, NAME)), 3)
            self.assertIn("homebrew", report["verified"])
            self.assertIn("store-en", report["errors"])


if __name__ == "__main__":
    unittest.main()
