#!/usr/bin/env bash
# Archive, export, and (optionally) upload Mark Assist to App Store Connect / TestFlight.
#
#   ./scripts/testflight.sh                 # build + export a signed .ipa only
#   ./scripts/testflight.sh --upload        # build, export, validate, upload
#   ./scripts/testflight.sh --build 7 --upload
#
# Upload needs an App Store Connect API key with App Manager (or Admin) role:
#   App Store Connect > Users and Access > Integrations > App Store Connect API
#   Generate a key, then download AuthKey_<KEY_ID>.p8 (only downloadable once).
#
# Then either export these vars:
#   ASC_KEY_ID=XXXXXXXXXX
#   ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
# or drop the .p8 at ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
# and set just ASC_KEY_ID + ASC_ISSUER_ID.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT="MarkingAssistant.xcodeproj"
SCHEME="MarkingAssistant"
ARCHIVE="$ROOT/build/archive/MarkingAssistant.xcarchive"
EXPORT_DIR="$ROOT/build/export"
EXPORT_PLIST="$ROOT/scripts/exportOptions.plist"
KEY_DIR="$HOME/.appstoreconnect/private_keys"

UPLOAD=0
BUILD_NUMBER=""
# One place to bump for a release. TestFlight only needs the build number to
# rise; the marketing version is what the App Store shows.
APP_VERSION="${APP_VERSION:-1.4}"

usage() {
  cat <<'EOF'
Archive, export, and (optionally) upload Mark Assist to App Store Connect / TestFlight.

  ./scripts/testflight.sh                  # build + export a signed .ipa only
  ./scripts/testflight.sh --upload         # build, export, validate, upload
  ./scripts/testflight.sh --build 7 --upload

Upload needs an App Store Connect API key with App Manager (or Admin) role:
  App Store Connect > Users and Access > Integrations > App Store Connect API
  Generate a key, then download AuthKey_<KEY_ID>.p8 (only downloadable once).

Then set ASC_KEY_ID and ASC_ISSUER_ID, and place the key at
  ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --upload) UPLOAD=1; shift ;;
    --build)  BUILD_NUMBER="${2:?--build needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
  esac
done

# Monotonic default build number: TestFlight rejects a build number that has
# already been used for the same CFBundleShortVersionString.
if [[ -z "$BUILD_NUMBER" ]]; then
  BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
fi

if [[ "$UPLOAD" == "1" ]]; then
  : "${ASC_KEY_ID:?set ASC_KEY_ID (App Store Connect > Users and Access > Integrations)}"
  : "${ASC_ISSUER_ID:?set ASC_ISSUER_ID (App Store Connect > Users and Access > Integrations)}"
  KEY_FILE="$KEY_DIR/AuthKey_${ASC_KEY_ID}.p8"
  if [[ ! -f "$KEY_FILE" ]]; then
    echo "error: API key not found at $KEY_FILE" >&2
    echo "       move your downloaded .p8 there (mkdir -p \"$KEY_DIR\")" >&2
    exit 1
  fi
fi

echo "==> Regenerating project from project.yml"
xcodegen generate >/dev/null

echo "==> Archiving $APP_VERSION ($BUILD_NUMBER) for generic/platform=iOS"
rm -rf "$ARCHIVE" "$EXPORT_DIR"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  MARKETING_VERSION="$APP_VERSION" \
  archive | tail -5

echo "==> Exporting App Store .ipa"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -allowProvisioningUpdates | tail -3

IPA="$EXPORT_DIR/MarkingAssistant.ipa"
[[ -f "$IPA" ]] || { echo "error: no .ipa produced" >&2; exit 1; }
echo "==> Built $(du -h "$IPA" | cut -f1) ipa: $IPA"

if [[ "$UPLOAD" == "0" ]]; then
  echo
  echo "Upload it with:"
  echo "  xcrun altool --upload-app -f \"$IPA\" --type ios \\"
  echo "    --apiKey \"\$ASC_KEY_ID\" --apiIssuer \"\$ASC_ISSUER_ID\""
  exit 0
fi

echo "==> Validating with App Store Connect"
xcrun altool --validate-app -f "$IPA" --type ios \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

echo "==> Uploading"
xcrun altool --upload-app -f "$IPA" --type ios \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

echo
echo "Uploaded $APP_VERSION ($BUILD_NUMBER). Processing usually takes 5-30 min."
echo "Then: App Store Connect > TestFlight > (app) > Internal Testing > add build to a group."
