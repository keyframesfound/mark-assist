#!/bin/bash
# Reads REVERSED_CLIENT_ID from GoogleService-Info.plist and registers it as a
# URL scheme in Info.plist, so Google's OAuth redirect returns to the app.
# Runs automatically on `xcodegen generate`.
set -euo pipefail
cd "$(dirname "$0")/.."

GOOGLE_PLIST="MarkingAssistant/Support/GoogleService-Info.plist"
APP_PLIST="MarkingAssistant/Support/Info.plist"

REVERSED=$(/usr/libexec/PlistBuddy -c "Print :REVERSED_CLIENT_ID" "$GOOGLE_PLIST" 2>/dev/null || echo "")

if [ -z "$REVERSED" ] || [[ "$REVERSED" == *PASTE* ]]; then
  echo "[sync-google-scheme] Google credentials not set yet — keeping placeholder URL scheme."
  exit 0
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 $REVERSED" "$APP_PLIST"
echo "[sync-google-scheme] Registered URL scheme: $REVERSED"
