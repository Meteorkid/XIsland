#!/usr/bin/env python3
"""选择正式包签名身份，核对应用与随包工具。只读取公开指纹和签名中的证书。"""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path


PIN = Path(__file__).resolve().parents[1] / "Config/ReleaseSigningCertificate.json"


def release_identity() -> tuple[str, str]:
    pin = json.loads(PIN.read_text(encoding="utf-8"))
    if (not isinstance(pin, dict)
            or not isinstance(pin.get("codesign"), str)
            or not re.fullmatch(r"[0-9A-Fa-f]{40}", pin["codesign"])
            or not isinstance(pin.get("sha256"), str)
            or not re.fullmatch(r"[0-9A-Fa-f]{64}", pin["sha256"])):
        raise ValueError("invalid release certificate fingerprints")
    return pin["codesign"].upper(), pin["sha256"].lower()


def verify_metadata(app: Path, version: str) -> None:
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier") != "dev.xisland.app"
            or info.get("CFBundleShortVersionString") != version or info.get("CFBundleVersion") != version):
        raise ValueError("DMG 内应用身份或版本不匹配")
    for name, field in [("UpdateSigningKeyID", "XIslandUpdateKeyID"),
                        ("UpdateSigningPublicKey", "XIslandUpdatePublicKey")]:
        expected = (PIN.parent / (name + ".txt")).read_text(encoding="utf-8").strip()
        if not expected or info.get(field) != expected:
            raise ValueError("包内更新公钥与发布配置不一致")


def verify_certificates(app: Path) -> None:
    identity, digest = release_identity()
    for entry in (app, *app.rglob("*")):
        required = 0o555 if entry.is_dir() else 0o444
        if entry.stat().st_mode & required != required:
            raise ValueError(f"bundle item inaccessible to other accounts: {entry.name}")
    binaries = app / "Contents/MacOS"
    for filename in ("XIsland", "di-bridge", "xisland-update-verify"):
        binary = binaries / filename
        if not binary.is_file() or binary.is_symlink() or binary.stat().st_mode & 0o555 != 0o555:
            raise ValueError(f"missing or inaccessible executable: {filename}")
        item = app if filename == "XIsland" else binary
        # 每个组件使用空目录。无证书的签名不能复用上一个组件的提取结果。
        with tempfile.TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "leaf"
            subprocess.run(["codesign", "-d", f"--extract-certificates={prefix}", item],
                           check=True, capture_output=True, timeout=30)
            leaf = prefix.with_name("leaf0").read_bytes()
            # SHA-1 仅用作 macOS 身份选择器，证书完整性由 SHA-256 核对。
            if (hashlib.sha256(leaf).hexdigest() != digest
                    or hashlib.sha1(leaf, usedforsecurity=False).hexdigest().upper() != identity):
                raise ValueError(f"unexpected release certificate on {item.name}")


def main() -> int:
    try:
        if len(sys.argv) == 2 and sys.argv[1] == "identity":
            identity, _ = release_identity()
            requested = os.environ.get("CODESIGN_IDENTITY", "")
            if requested and requested.upper() != identity:
                raise ValueError("the requested identity differs from the pinned release identity")
            print(identity)
        elif len(sys.argv) == 3 and sys.argv[1] == "verify":
            app = Path(sys.argv[2])
            subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True, timeout=90)
            verify_metadata(app, (PIN.parents[1] / "VERSION").read_text().strip())
            verify_certificates(app)
        else:
            raise ValueError("usage: release_signing.py identity | verify APP")
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as exc:
        print(f"Release signing check failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
