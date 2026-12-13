#!/usr/bin/env python3
"""Create an Ad Hoc provisioning profile for the OTA (itms-services) build.

App Store distribution profiles cannot be installed directly on a device: they only
authorize installation through the App Store. Web distribution (`itms-services://`) needs
an Ad Hoc profile that explicitly lists the target device UDIDs, signed with the
Apple Distribution certificate.

Usage:
    python3 scripts/create_adhoc_profile.py --udid <UDID> [--udid <UDID> ...]

Requires the App Store Connect API key configured in
~/.appstoreconnect/voiceinput.env or
/Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import pathlib
import plistlib
import time
import urllib.error
import urllib.request
from urllib.parse import quote

ENV_CANDIDATES = [
    pathlib.Path.home() / ".appstoreconnect" / "voiceinput.env",
    pathlib.Path("/Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env"),
]
BUNDLE_IDENTIFIERS = [
    "work.1agents.VoiceInput",
    "work.1agents.VoiceInput.Keyboard",
    "work.1agents.VoiceInput.LiveActivity",
]


def load_env() -> dict:
    env: dict = {}
    for path in ENV_CANDIDATES:
        if not path.is_file():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip().strip('"').strip("'")
        if env:
            break
    missing = [k for k in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH") if k not in env]
    if missing:
        raise SystemExit(f"missing ASC config: {missing}")
    return env


def jwt(env: dict) -> str:
    import base64
    import subprocess
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

    key = serialization.load_pem_private_key(pathlib.Path(env["ASC_KEY_PATH"]).read_bytes(), password=None)
    b64 = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=").decode()
    header = b64(json.dumps({"alg": "ES256", "kid": env["ASC_KEY_ID"], "typ": "JWT"}).encode())
    now = int(time.time())
    payload = b64(json.dumps({"iss": env["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"}).encode())
    signature = key.sign(f"{header}.{payload}".encode(), ec.ECDSA(hashes.SHA256()))
    r, s = decode_dss_signature(signature)
    return f"{header}.{payload}.{b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def api(env: dict, token: str, path: str, method: str = "GET", body: dict | None = None):
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(
        f"https://api.appstoreconnect.apple.com{path}",
        data=data,
        method=method,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status, json.loads(response.read().decode() or "{}")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode()


def distribution_certificate_ids(env: dict, token: str) -> list[str]:
    """Return the Apple Distribution certificate ids used to sign the Ad Hoc profile."""
    status, certificates = api(env, token, "/v1/certificates?limit=50")
    ids = [
        c["id"]
        for c in certificates.get("data", [])
        if c["attributes"].get("certificateType") == "DISTRIBUTION"
    ]
    if not ids:
        raise SystemExit("no Apple Distribution certificate found in the account")
    return ids


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--udid", action="append", required=True, help="device UDID (repeatable)")
    parser.add_argument("--name", default="VoiceInput OTA")
    parser.add_argument("--device-class", default="IPAD", choices=["IPHONE", "IPAD"])
    parser.add_argument("--out-dir", default=str(pathlib.Path.home() / ".appstoreconnect" / "profiles"))
    args = parser.parse_args()
    _ = args.device_class  # deviceClass cannot be set on CREATE; the portal infers it.

    env = load_env()
    token = jwt(env)
    out_dir = pathlib.Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Register devices that are not known to the portal yet.
    status, devices = api(env, token, "/v1/devices?limit=100")
    known = {d["attributes"].get("udid") for d in devices.get("data", [])}
    device_ids: list[str] = []
    for udid in args.udid:
        if udid in known:
            match = next(d for d in devices["data"] if d["attributes"].get("udid") == udid)
            device_ids.append(match["id"])
            print(f"device already registered: {udid}")
            continue
        status, created = api(
            env, token, "/v1/devices", "POST",
            {"data": {"type": "devices", "attributes": {
                "name": f"OTA {udid[-6:]}",
                "udid": udid,
                "platform": "IOS",
            }}},
        )
        if status != 201:
            print(f"failed to register {udid}: {status} {created}", file=os.sys.stderr)
            raise SystemExit(1)
        device_ids.append(created["data"]["id"])
        print(f"registered device: {udid} -> {created['data']['id']}")

    # 2. Resolve bundle ids.
    status, bundles = api(env, token, "/v1/bundleIds?limit=100")
    by_identifier = {b["attributes"]["identifier"]: b["id"] for b in bundles.get("data", [])}
    missing = [b for b in BUNDLE_IDENTIFIERS if b not in by_identifier]
    if missing:
        raise SystemExit(f"bundle ids not found in portal: {missing}")

    # 3. Create one Ad Hoc profile per bundle id: the API's `bundleId` relationship
    #    accepts a single bundle, but the app ships a host app plus two extensions.
    certificate_ids = distribution_certificate_ids(env, token)
    import datetime

    suffix = datetime.datetime.now().strftime("%Y%m%d%H%M")
    for identifier in BUNDLE_IDENTIFIERS:
        profile_name = f"{args.name} ({identifier}) {suffix}"
        # Reuse an existing ACTIVE profile only if it already contains every requested device.
        status, existing = api(
            env, token,
            "/v1/profiles?filter[name]=" + quote(profile_name, safe="") + "&limit=20",
        )
        reused = None
        for candidate in existing.get("data", []) if isinstance(existing, dict) else []:
            if candidate["attributes"].get("profileState") != "ACTIVE":
                continue
            device_rel = (candidate.get("relationships", {}).get("devices") or {}).get("data") or []
            content = (candidate.get("attributes") or {}).get("profileContent")
            if content:
                try:
                    parsed = plistlib.loads(base64.b64decode(content))
                    if set(parsed.get("ProvisionedDevices") or []) >= set(args.udid):
                        reused = candidate["id"]
                        break
                except Exception:
                    pass
        if reused:
            print(f"reusing existing profile for {identifier}: {reused}")
            profile_id = reused
        else:
            body = {
                "data": {
                    "type": "profiles",
                    "attributes": {"name": profile_name, "profileType": "IOS_APP_ADHOC"},
                    "relationships": {
                        "bundleId": {"data": {"type": "bundleIds", "id": by_identifier[identifier]}},
                        "devices": {"data": [{"type": "devices", "id": d} for d in device_ids]},
                        "certificates": {"data": [{"type": "certificates", "id": c} for c in certificate_ids]},
                    },
                }
            }
            status, created = api(env, token, "/v1/profiles", "POST", body)
            if status != 201:
                print(f"profile creation failed for {identifier}: {status} {created}", file=os.sys.stderr)
                raise SystemExit(1)
            profile_id = created["data"]["id"]
            print(f"created Ad Hoc profile for {identifier}: {profile_id}")

        # 4. Download it — the profile content is embedded in the resource itself.
        status, profile = api(env, token, f"/v1/profiles/{profile_id}")
        content = (profile.get("data", {}).get("attributes", {}) or {}).get("profileContent")
        if status != 200 or not content:
            print(f"profile download failed: {status} {profile}", file=os.sys.stderr)
            raise SystemExit(1)
        target = out_dir / f"VoiceInput-OTA-{identifier}.mobileprovision"
        target.write_bytes(base64.b64decode(content))
        target.chmod(0o600)
        print(f"saved profile: {target}")

    print("\nInstall these profiles on the device first: Settings > General > VPN & Device Management.")


if __name__ == "__main__":
    main()
