#!/usr/bin/env bash
# 完成 0.4.0 的发布收尾：公证 → 上传 DMG → 发布 GitHub Release。
# 前置条件：钥匙串里已存好 notarytool 凭据（profile: VoiceInputNotary）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' VoiceInputMac.app/Contents/Info.plist)"
DMG="$ROOT/dist/VoiceInputMac-${VERSION}.dmg"

echo "==> notarizing $DMG"
./scripts/notarize.sh "$DMG"

echo "==> verifying stapled ticket"
xcrun stapler validate "$DMG"
spctl -a -vvv -t install "$DMG" 2>&1 | tail -2

echo "==> attaching dmg to release v${VERSION}"
HOME=/Users/scott gh release upload "v${VERSION}" "$DMG" --clobber

echo "==> publishing release"
HOME=/Users/scott gh release edit "v${VERSION}" --draft=false

HOME=/Users/scott gh release view "v${VERSION}" --json tagName,name,isDraft,url,assets
