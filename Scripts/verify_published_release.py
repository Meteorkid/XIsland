#!/usr/bin/env python3
"""只读核对最新 macOS 正式包在 GitHub、官网、主线和独立 Tap 的实际下载。"""

from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
from html.parser import HTMLParser
from pathlib import Path
from typing import Callable
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from release_signing import verify_certificates

ROOT = Path(__file__).resolve().parents[1]
PUBLIC_KEY = ROOT / "Config/UpdateSigningPublicKey.txt"
KEY_ID = (ROOT / "Config/UpdateSigningKeyID.txt").read_text().strip()
API = "https://api.github.com/repos/Meteorkid/XIsland"
LATEST = API + "/releases/latest"
RAW = "https://raw.githubusercontent.com/Meteorkid/"
STORE = "https://www.imagentx.top"
DOWNLOAD = STORE + "/api/download/xisland?file=dmg"
METADATA_LIMIT = 2 * 1024 * 1024
DMG_LIMIT = 128 * 1024 * 1024
Fetch = Callable[[str, int], bytes]


class CheckError(Exception):
    """只向日志写入固定诊断，避免暴露临时下载地址和请求头。"""


def require(valid: bool, message: str) -> None:
    if not valid:
        raise CheckError(message)


def asset_url(version: str, name: str) -> str:
    return f"https://github.com/Meteorkid/XIsland/releases/download/v{version}/{name}"


def check_redirect(source: str, target: str, version: str) -> None:
    parts = urlsplit(target)
    host = parts.hostname or ""
    require(parts.scheme == "https" and parts.netloc.lower() == host, "下载跳转必须使用可信 HTTPS 地址")
    if source == DOWNLOAD:
        suffix = f"/releases/xisland/{version}/XIsland-{version}.dmg"
        require(host.endswith(".r2.cloudflarestorage.com") and parts.path.endswith(suffix),
                "官网重定向的存储位置或版本不匹配")
    else:
        require(urlsplit(source).hostname in ("github.com", "release-assets.githubusercontent.com")
                and host in ("release-assets.githubusercontent.com", "objects.githubusercontent.com"),
                "GitHub 资产跳转来源不匹配")


def latest_from_cli(limit: int) -> bytes:
    """共享出口常会用尽匿名额度，只允许 gh 访问固定的官方元数据接口。"""
    try:
        result = subprocess.run(
            ["gh", "api", "--hostname", "github.com", "repos/Meteorkid/XIsland/releases/latest"],
            capture_output=True, timeout=45,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise CheckError("GitHub API 已限流，请稍后重试或配置 gh") from None
    require(result.returncode == 0 and 0 < len(result.stdout) <= limit,
            "GitHub API 已限流，gh 无法读取正式版")
    return result.stdout


def fetcher(version: str) -> Fetch:
    class Redirects(HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            check_redirect(req.full_url, newurl, version)
            if req.full_url == DOWNLOAD:
                require("no-store" in headers.get("Cache-Control", "").lower(),
                        "官网临时下载链接缺少 no-store")
            return super().redirect_request(req, fp, code, msg, headers, newurl)

    client = build_opener(Redirects())

    def fetch(url: str, limit: int) -> bytes:
        request = Request(url, headers={"User-Agent": "XIsland-Release-Check", "Cache-Control": "no-cache"})
        if url.startswith(API + "/") and os.getenv("GH_TOKEN"):
            request.add_unredirected_header("Authorization", "Bearer " + os.environ["GH_TOKEN"])
        for attempt in range(3):
            try:
                with client.open(request, timeout=55) as response:
                    require(response.status == 200, f"HTTP {response.status}")
                    if url == DOWNLOAD:
                        require(response.geturl() != DOWNLOAD, "官网下载缺少私有存储跳转")
                    data = response.read(limit + 1)
                    require(0 < len(data) <= limit, "文件为空或超过预期上限")
                    return data
            except HTTPError as error:
                error.close()
                if url == LATEST and error.code == 403 and error.headers.get("X-RateLimit-Remaining") == "0":
                    return latest_from_cli(limit)
                if attempt == 2 or error.code not in (408, 429, 500, 502, 503, 504):
                    raise CheckError(f"HTTP {error.code}") from None
            except (URLError, OSError, http.client.HTTPException):
                if attempt == 2:
                    raise CheckError("网络或 TLS 连接失败，已重试") from None
            time.sleep(2 ** attempt)
        raise CheckError("无法下载")
    return fetch


def release_files(release: dict, version: str) -> dict:
    require(release.get("tag_name") == "v" + version and release.get("draft") is False
            and release.get("prerelease") is False and bool(release.get("published_at")),
            "GitHub Latest 不是预期的稳定版本")
    files = {}
    for suffix in ("dmg", "manifest.json", "manifest.sig"):
        name = f"XIsland-{version}.{suffix}"
        found = [a for a in release["assets"] if a.get("name") == name]
        require(len(found) == 1, f"{name} 缺失或重复")
        asset = found[0]
        require(asset.get("state") == "uploaded" and asset.get("browser_download_url") == asset_url(version, name),
                f"{name} 上传状态或下载地址错误")
        limit = DMG_LIMIT if suffix == "dmg" else 65536
        require(type(asset.get("size")) is int and 0 < asset["size"] <= limit
                and re.fullmatch(r"sha256:[0-9a-f]{64}", asset.get("digest") or ""),
                f"{name} 大小或摘要无效")
        files[suffix] = asset
    dmg = files["dmg"]
    checksums = re.findall(rf"^{re.escape(dmg['name'])} SHA256: ([0-9a-fA-F]{{64}})\s*$",
                           release.get("body") or "", flags=re.MULTILINE)
    require(len(checksums) == 1 and checksums[0].lower() == dmg["digest"][7:], "发行说明校验值不匹配")
    return files


def cask_url(text: str, version: str, digest: str) -> str:
    # 只解析项目维护的固定 Cask 格式，绝不执行从网络下载的 Ruby。
    def field(key: str) -> str:
        values = re.findall(rf'^\s*{key}\s+"([^"\n]+)"\s*,?\s*$', text, flags=re.MULTILINE)
        require(len(values) == 1, f"Cask {key} 缺失或重复")
        return values[0]

    require(field("version") == version, "Cask 版本不一致")
    require(field("sha256") == digest, "Cask SHA-256 不一致")
    url = field("url").replace("#{version}", version)
    require(url == asset_url(version, f"XIsland-{version}.dmg"), "Cask 指向了错误的下载地址")
    return url


class DownloadCard(HTMLParser):
    def __init__(self):
        super().__init__()
        self.labels: list[str] = []
        self.active = False
        self.target = ""

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            href = dict(attrs).get("href") or ""
            # 没有前导斜杠的相对路径在语言页会解析到 /zh/products/api/...。
            self.active = href in (DOWNLOAD, DOWNLOAD.removeprefix(STORE))
            if self.active:
                self.target = urljoin(STORE, href)
                self.labels.append("")

    def handle_data(self, data):
        if self.active:
            self.labels[-1] += data

    def handle_endtag(self, tag):
        if tag == "a":
            self.active = False


def store_button(html: str, version: str, digest: str) -> str:
    card = DownloadCard()
    card.feed(html)
    card.close()
    require(bool(card.labels), "没有找到 X Island 的 DMG 下载按钮")
    # 英文按钮上一句的句点可能紧邻版本号，但不能把 12.4.0 当成 2.4.0。
    pattern = rf"(?<!\d)(?<!\d\.){re.escape(version)}\s*·\s*SHA-256\s+{digest[:12]}(?![0-9a-fA-F])"
    require(all(re.search(pattern, label) for label in card.labels), "下载按钮内的版本或 SHA-256 前缀不匹配")
    return card.target


def check_manifest(payload: bytes, version: str, digest: str) -> None:
    manifest = json.loads(payload)
    expected = dict(schema=1, version=version, key_id=KEY_ID, sha256=digest, dmg=f"XIsland-{version}.dmg")
    require(manifest == expected and type(manifest["schema"]) is int, "签名清单与版本、文件名、公钥 ID 或摘要不符")


def check_signature(manifest: bytes, signature: bytes) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        data, sig = Path(tmp) / "manifest.json", Path(tmp) / "manifest.sig"
        data.write_bytes(manifest)
        sig.write_bytes(signature)
        result = subprocess.run(["swift", str(ROOT / "Scripts/update-signing.swift"), "verify",
                                 str(PUBLIC_KEY), str(data), str(sig)], capture_output=True, timeout=120)
        require(result.returncode == 0, "Ed25519 清单签名验证失败")


def check_dmg(data: bytes, size: int, digest: str) -> None:
    require(len(data) == size, "DMG 字节数不匹配")
    require(hashlib.sha256(data).hexdigest() == digest, "DMG SHA-256 不匹配")
    require(len(data) >= 512 and data[-512:-508] == b"koly", "DMG 尾部格式不正确")


def check_bundle(data: bytes, version: str) -> None:
    """只挂载签名和摘要都已验证的包。其余渠道必须得到相同摘要。"""
    def run(*args) -> None:
        result = subprocess.run(args, capture_output=True, timeout=90)
        require(result.returncode == 0, f"{args[0]} {args[1]} 检查失败")

    with tempfile.TemporaryDirectory() as tmp:
        image, mount = Path(tmp) / "release.dmg", Path(tmp) / "mounted"
        image.write_bytes(data)
        run("hdiutil", "verify", image)
        run("hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, image)
        try:
            app = mount / "X Island.app"
            run("codesign", "--verify", "--deep", "--strict", app)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            require(info.get("CFBundleIdentifier") == "dev.xisland.app" and
                    info.get("CFBundleShortVersionString") == info.get("CFBundleVersion") == version,
                    "DMG 内应用身份或版本不匹配")
            require(info.get("XIslandUpdateKeyID") == KEY_ID and
                    info.get("XIslandUpdatePublicKey") == PUBLIC_KEY.read_text().strip(),
                    "包内更新公钥与发布配置不一致")
            try:
                verify_certificates(app)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                raise CheckError("应用或辅助工具的发行签名证书不匹配") from exc
        finally:
            run("hdiutil", "detach", mount)


def audit(version: str, fetch: Fetch, save: Path | None = None) -> dict:
    require(bool(re.fullmatch(r"\d+\.\d+\.\d+", version)), "请指定稳定版版本号")
    files = release_files(json.loads(fetch(LATEST, METADATA_LIMIT)), version)
    dmg = files["dmg"]
    sha = dmg["digest"][7:]
    size = dmg["size"]

    def asset(kind: str) -> bytes:
        meta = files[kind]
        data = fetch(meta["browser_download_url"], meta["size"])
        require(len(data) == meta["size"] and "sha256:" + hashlib.sha256(data).hexdigest() == meta["digest"],
                f"{kind} 资产校验失败")
        return data

    manifest, signature = asset("manifest.json"), asset("manifest.sig")
    check_signature(manifest, signature)
    check_manifest(manifest, version, sha)
    report = {"version": version, "sha256": sha, "bytes": size, "signature": "Ed25519",
              "verified": [], "errors": {}}

    def cask(repo: str) -> str:
        raw = fetch(RAW + repo + "/main/Casks/x-island.rb", METADATA_LIMIT)
        return cask_url(raw.decode(), version, sha)

    def main_download() -> str:
        current = fetch(RAW + "XIsland/main/VERSION", 128).decode().strip()
        require(current == version, "GitHub main 的 VERSION 不匹配")
        return cask("XIsland")

    def store(lang: str) -> str:
        raw = fetch(f"{STORE}/{lang}/products/xisland", METADATA_LIMIT)
        return store_button(raw.decode(), version, sha)

    # 即使多个入口最终解析到同一地址，也逐一发起实际下载，不复用本地安装包。
    routes = {
        "github": lambda: dmg["browser_download_url"],
        "main": main_download,
        "homebrew": lambda: cask("homebrew-tap"),
        "store-zh": lambda: store("zh"),
        "store-en": lambda: store("en"),
    }
    for channel, resolve in routes.items():
        try:
            data = fetch(resolve(), size)
            check_dmg(data, size, sha)
        except CheckError as exc:
            report["errors"][channel] = str(exc)
            continue
        except (ValueError, OSError):
            report["errors"][channel] = "下载入口响应无效"
            continue
        # 首个摘要一致的包必须通过包内检查。失败意味着所有同摘要副本均不可用。
        if not report["verified"]:
            check_bundle(data, version)
        if save:
            with (save / f"{channel}.dmg").open("xb") as handle:
                handle.write(data)
        report["verified"].append(channel)
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", default="", help="默认使用此检出的 VERSION")
    parser.add_argument("--save-dir", type=Path, help="可选。仅将已验证的 DMG 保存到新的空目录")
    args = parser.parse_args()
    current = (ROOT / "VERSION").read_text().strip()
    version = args.version.removeprefix("v") if args.version else current
    try:
        require(version == current, "当前检出版本与发布目标不一致")
        if args.save_dir:
            args.save_dir.mkdir(parents=True, exist_ok=True)
            require(not any(args.save_dir.iterdir()), "验证副本目录必须为空")
        result = audit(version, fetcher(version), args.save_dir)
    except CheckError as error:
        print(f"发布校验失败 · {error}", file=sys.stderr)
        return 1
    except (KeyError, ValueError, TypeError, AttributeError, OSError,
            plistlib.InvalidFileException, subprocess.TimeoutExpired):
        print("发布校验失败 · 响应格式错误或本地校验工具不可用", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return int(bool(result["errors"]))


if __name__ == "__main__":
    sys.exit(main())
