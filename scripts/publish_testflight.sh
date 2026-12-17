#!/usr/bin/env bash
set -euo pipefail

# Build a Release archive of VoiceInputiOS and upload it to TestFlight via
# App Store Connect API Key (.p8) + Apple Cloud Managed Distribution signing.
#
# Usage:
#   ASC_KEY_ID=XXXXXXXXXX \
#   ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
#   ASC_KEY_PATH=/Users/scott/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8 \
#     ./scripts/publish_testflight.sh
#
# Or save those three variables in either location and simply run: make ios-testflight
#   /Users/scott/.appstoreconnect/voiceinput.env
#   /Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env
#
# Pass --archive-only to verify the Release .xcarchive locally without uploading.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCHIVE_ONLY=0
if [[ "${1:-}" == "--archive-only" ]]; then
  ARCHIVE_ONLY=1
fi

for ENV_FILE in \
  "${ASC_ENV_FILE:-}" \
  "/Users/scott/.appstoreconnect/voiceinput.env" \
  "/Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env"; do
  if [[ -n "$ENV_FILE" && -f "$ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    break
  fi
done

ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"
ASC_KEY_PATH="${ASC_KEY_PATH:-}"

if [[ -z "$ASC_KEY_PATH" && -n "$ASC_KEY_ID" ]]; then
  for candidate in \
    "$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8" \
    "/Users/scott/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8" \
    "/Users/scott/.private_keys/AuthKey_${ASC_KEY_ID}.p8"; do
    if [[ -f "$candidate" ]]; then
      ASC_KEY_PATH="$candidate"
      break
    fi
  done
fi

if [[ "$ARCHIVE_ONLY" -eq 0 ]]; then
  if [[ -z "$ASC_KEY_ID" || -z "$ASC_ISSUER_ID" || -z "$ASC_KEY_PATH" ]]; then
    cat >&2 <<'EOF'
error: missing App Store Connect API Key configuration.

Required variables (env or /Users/scott/.appstoreconnect/voiceinput.env):
  ASC_KEY_ID="XXXXXXXXXX"
  ASC_ISSUER_ID="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  ASC_KEY_PATH="/Users/scott/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8"
EOF
    exit 2
  fi
  if [[ ! -f "$ASC_KEY_PATH" ]]; then
    echo "error: ASC_KEY_PATH not found: $ASC_KEY_PATH" >&2
    exit 2
  fi
fi

# Strictly increasing numeric build number unless caller overrides IOS_BUILD_NUMBER.
BUILD_NUM="${IOS_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
MARKETING_VER="${IOS_MARKETING_VERSION:-1.0.0}"

echo "==> Preparing llama.xcframework and generating Xcode project (v${MARKETING_VER} build ${BUILD_NUM})"
"$ROOT/scripts/fetch_llama_xcframework.sh" "$ROOT/Vendor/llama.xcframework"
python3 "$ROOT/scripts/generate_ios_xcodeproj.py"

mkdir -p "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
cp -f "/Users/scott/Documents/11-基础设施/ios-dev-signing/profiles/"*.mobileprovision \
  "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/" 2>/dev/null || true

WORK_DIR="$ROOT/tmp/ios-testflight"
ARCHIVE_PATH="$WORK_DIR/VoiceInputiOS.xcarchive"
EXPORT_PATH="$WORK_DIR/export"
DERIVED_PATH="$ROOT/tmp/ios-derived"

rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"
mkdir -p "$WORK_DIR"

echo "==> Archiving VoiceInputiOS (Release)..."
xcodebuild \
  -project "$ROOT/iOS/VoiceInputiOS.xcodeproj" \
  -scheme VoiceInputiOS \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_PATH" \
  -archivePath "$ARCHIVE_PATH" \
  CURRENT_PROJECT_VERSION="$BUILD_NUM" \
  MARKETING_VERSION="$MARKETING_VER" \
  archive

"$ROOT/scripts/verify_no_dev_capture.sh" \
  "$ARCHIVE_PATH/Products/Applications/VoiceInputiOS.app/VoiceInputiOS" \
  "$ARCHIVE_PATH/Products/Applications/VoiceInputiOS.app/PlugIns/VoiceInputKeyboard.appex/VoiceInputKeyboard"

if [[ "$ARCHIVE_ONLY" -eq 1 ]]; then
  echo "==> Archive verified at: $ARCHIVE_PATH"
  exit 0
fi

echo "==> Cloud-signing and uploading to TestFlight (App Store Connect)..."
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$ROOT/iOS/ExportOptions-AppStore.plist" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"

echo "==> Upload complete! Build ${MARKETING_VER} (${BUILD_NUM}) submitted to TestFlight."
