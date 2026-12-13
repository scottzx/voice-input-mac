#!/usr/bin/env python3
"""Package a signed VoiceInputiOS.app into a verified IPA + Apple OTA manifest + HTML page,
and optionally serve it over HTTP for Tailscale HTTPS OTA distribution."""

from __future__ import annotations

import argparse
from datetime import datetime
from functools import partial
import hashlib
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
from urllib.parse import quote
import zipfile

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_APP = ROOT / "tmp/ios-derived/Build/Products/Debug-iphoneos/VoiceInputiOS.app"
DEFAULT_OUT_DIR = ROOT / "dist/ios-ota"
DEFAULT_BUNDLE_ID = "work.1agents.VoiceInput"
DEFAULT_BASE_URL = "https://scott-mac.tailfb4720.ts.net:8466"


def package_ipa(app: Path, out_dir: Path, base_url: str, bundle_id: str) -> dict:
    app = app.resolve()
    out_dir = out_dir.resolve()
    base_url = base_url.rstrip("/")

    if app.suffix != ".app" or not app.is_dir():
        raise ValueError(f"App bundle not found: {app}")
    with (app / "Info.plist").open("rb") as f:
        info = plistlib.load(f)
    if info.get("CFBundleIdentifier") != bundle_id:
        raise ValueError(f"Expected {bundle_id}, got {info.get('CFBundleIdentifier')}")
    if not (app / "embedded.mobileprovision").is_file():
        raise ValueError("App has no embedded.mobileprovision; build a signed iOS app first")

    out_dir.mkdir(parents=True, exist_ok=True)
    ipa_path = out_dir / "VoiceInputiOS.ipa"

    with tempfile.TemporaryDirectory(prefix=".ipa-stage-", dir=out_dir) as tmp:
        work = Path(tmp)
        payload = work / "Payload"
        payload.mkdir()
        staged_app = payload / app.name
        subprocess.run(["ditto", "--norsrc", "--noextattr", str(app), str(staged_app)], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(staged_app)], check=True)

        tmp_ipa = work / "VoiceInputiOS.ipa"
        subprocess.run(
            ["ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(payload), str(tmp_ipa)],
            check=True,
        )

        # Verify ZIP integrity, absence of AppleDouble files, execute bit, and codesign after extract.
        with zipfile.ZipFile(tmp_ipa) as zf:
            for member in zf.infolist():
                parts = member.filename.split("/")
                if any(p.startswith("._") or p == "__MACOSX" for p in parts):
                    raise ValueError(f"AppleDouble metadata found in IPA: {member.filename}")
            bad = zf.testzip()
            if bad:
                raise ValueError(f"IPA ZIP CRC failed: {bad}")
            prefix = f"Payload/{app.name}/"
            exe_info = zf.getinfo(prefix + info["CFBundleExecutable"])
            if not (exe_info.external_attr >> 16) & stat.S_IXUSR:
                raise ValueError("App executable lost execute bit inside IPA")
            extracted = work / "extracted"
            zf.extractall(extracted)
            for member in zf.infolist():
                mode = member.external_attr >> 16
                if mode:
                    (extracted / member.filename).chmod(stat.S_IMODE(mode))

        subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", str(extracted / "Payload" / app.name)],
            check=True,
        )

        sha = hashlib.sha256()
        with tmp_ipa.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                sha.update(chunk)
        sha_hex = sha.hexdigest()
        size_bytes = tmp_ipa.stat().st_size
        tmp_ipa.replace(ipa_path)

    version = str(info.get("CFBundleShortVersionString", "0.4.0"))
    build = str(info.get("CFBundleVersion", "1"))
    title = str(info.get("CFBundleDisplayName") or info.get("CFBundleName") or "Voice Input")
    short_hash = sha_hex[:10]
    built_at = datetime.now().strftime("%Y-%m-%d %H:%M:%S")

    ipa_url = f"{base_url}/VoiceInputiOS.ipa?v={short_hash}"
    manifest_url = f"{base_url}/manifest.plist?v={short_hash}"
    itms_url = f"itms-services://?action=download-manifest&url={quote(manifest_url, safe='')}"

    manifest = {
        "items": [
            {
                "assets": [
                    {
                        "kind": "software-package",
                        "url": ipa_url,
                    }
                ],
                "metadata": {
                    "bundle-identifier": bundle_id,
                    # Must equal the app's CFBundleVersion (the build number), not the
                    # marketing version — iOS rejects the install with "无法验证完整性"
                    # when the manifest version does not match the bundled app.
                    "bundle-version": build,
                    "kind": "software",
                    "title": title,
                },
            }
        ]
    }
    manifest_path = out_dir / "manifest.plist"
    with manifest_path.open("wb") as f:
        plistlib.dump(manifest, f, fmt=plistlib.FMT_XML)

    size_mb = size_bytes / (1024 * 1024)
    html = f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <title>{title} · Tailscale OTA</title>
  <style>
    :root {{ color-scheme: light dark; }}
    body {{
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
      background: #f5f5f7;
      color: #111113;
      display: flex;
      min-height: 100vh;
      align-items: center;
      justify-content: center;
      padding: 20px;
      box-sizing: border-box;
    }}
    @media (prefers-color-scheme: dark) {{
      body {{ background: #0c0c0e; color: #f5f5f7; }}
      .card {{ background: #18181b; border-color: rgba(255,255,255,0.08); }}
      .meta {{ background: rgba(255,255,255,0.05); color: #a1a1aa; }}
      .btn-primary {{ background: #f5f5f7; color: #111113; }}
      .btn-secondary {{ background: rgba(255,255,255,0.09); color: #f5f5f7; }}
    }}
    .card {{
      width: 100%;
      max-width: 420px;
      background: #ffffff;
      border: 1px solid rgba(0,0,0,0.06);
      border-radius: 22px;
      padding: 28px 24px;
      box-shadow: 0 10px 30px rgba(0,0,0,0.06);
      box-sizing: border-box;
    }}
    .badge {{
      display: inline-block;
      font-size: 12px;
      font-weight: 600;
      padding: 4px 10px;
      border-radius: 999px;
      background: rgba(128,128,128,0.14);
      margin-bottom: 12px;
    }}
    h1 {{ margin: 0 0 6px; font-size: 24px; letter-spacing: -0.3px; }}
    p.sub {{ margin: 0 0 20px; font-size: 14px; opacity: 0.68; line-height: 1.5; }}
    .btn {{
      display: block;
      text-align: center;
      text-decoration: none;
      font-size: 16px;
      font-weight: 600;
      padding: 14px 16px;
      border-radius: 14px;
      margin-bottom: 10px;
    }}
    .btn-primary {{ background: #111113; color: #ffffff; }}
    .btn-secondary {{ background: rgba(0,0,0,0.06); color: #111113; font-size: 14px; padding: 11px 16px; }}
    .meta {{
      margin-top: 18px;
      padding: 12px 14px;
      border-radius: 12px;
      background: rgba(0,0,0,0.04);
      font-size: 12px;
      line-height: 1.7;
      word-break: break-all;
      opacity: 0.85;
    }}
  </style>
</head>
<body>
  <main class="card">
    <span class="badge">Tailscale OTA · v{version} ({short_hash})</span>
    <h1>{title}</h1>
    <p class="sub">使用 iPhone <strong>Safari</strong> 打开本页，点击下方按钮即可经 Tailscale 无线覆盖安装更新（保留已下载离线模型与全部热词配置）。</p>
    <a class="btn btn-primary" href="{itms_url}">无线安装 / 更新 {title}</a>
    <a class="btn btn-secondary" href="/VoiceInputiOS.ipa?v={short_hash}">直接下载 IPA（{size_mb:.1f} MB）</a>
    <div class="meta">
      <div><strong>Bundle ID:</strong> {bundle_id}</div>
      <div><strong>构建时间:</strong> {built_at}</div>
      <div><strong>体积:</strong> {size_mb:.2f} MB（{size_bytes:,} B）</div>
      <div><strong>SHA-256:</strong> {sha_hex}</div>
    </div>
  </main>
</body>
</html>
"""
    (out_dir / "index.html").write_text(html, encoding="utf-8")

    meta = {
        "ipa": str(ipa_path),
        "manifest": str(manifest_path),
        "index": str(out_dir / "index.html"),
        "bundleIdentifier": bundle_id,
        "version": version,
        "build": build,
        "builtAt": built_at,
        "bytes": size_bytes,
        "sha256": sha_hex,
        "pageURL": f"{base_url}/",
        "manifestURL": manifest_url,
        "ipaURL": ipa_url,
        "itmsURL": itms_url,
    }
    (out_dir / "latest.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return meta


class OTARequestHandler(SimpleHTTPRequestHandler):
    extensions_map = {
        **SimpleHTTPRequestHandler.extensions_map,
        ".plist": "application/xml; charset=utf-8",
        ".ipa": "application/octet-stream",
        ".json": "application/json; charset=utf-8",
        ".html": "text/html; charset=utf-8",
    }

    def end_headers(self) -> None:
        clean_path = self.path.split("?", 1)[0]
        if clean_path in ("/", "/index.html", "/manifest.plist", "/latest.json"):
            self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
        self.send_header("Accept-Ranges", "bytes")
        super().end_headers()

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isfile(path) and "Range" in self.headers:
            range_hdr = self.headers["Range"]
            if range_hdr.startswith("bytes="):
                spec = range_hdr[len("bytes="):].split(",", 1)[0].strip()
                size = os.path.getsize(path)
                start_s, _, end_s = spec.partition("-")
                try:
                    start = int(start_s) if start_s else 0
                    end = int(end_s) if end_s else size - 1
                except ValueError:
                    return super().send_head()
                if 0 <= start <= end < size:
                    f = open(path, "rb")
                    f.seek(start)
                    self.send_response(HTTPStatus.PARTIAL_CONTENT)
                    self.send_header("Content-Type", self.guess_type(path))
                    self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
                    self.send_header("Content-Length", str(end - start + 1))
                    self.end_headers()
                    self._range_remaining = end - start + 1
                    return f
        self._range_remaining = None
        return super().send_head()

    def copyfile(self, source, outputfile) -> None:
        remaining = getattr(self, "_range_remaining", None)
        if remaining is None:
            return super().copyfile(source, outputfile)
        while remaining > 0:
            buf = source.read(min(64 * 1024, remaining))
            if not buf:
                break
            outputfile.write(buf)
            remaining -= len(buf)


def serve(out_dir: Path, host: str, port: int) -> None:
    handler = partial(OTARequestHandler, directory=str(out_dir.resolve()))
    server = ThreadingHTTPServer((host, port), handler)
    print(f"Serving {out_dir} on http://{host}:{port}", flush=True)
    server.serve_forever()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--base-url", default=DEFAULT_BASE_URL)
    parser.add_argument("--bundle-id", default=DEFAULT_BUNDLE_ID)
    parser.add_argument("--serve-only", action="store_true", help="Only run HTTP server without repackaging")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18466)
    args = parser.parse_args()

    if not args.serve_only:
        meta = package_ipa(args.app, args.out_dir, args.base_url, args.bundle_id)
        print(json.dumps(meta, ensure_ascii=False, indent=2))
    else:
        serve(args.out_dir, args.host, args.port)


if __name__ == "__main__":
    main()
