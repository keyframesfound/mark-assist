#!/bin/zsh
# Copies the Quiz 2C fixture into a booted simulator's app container so the
# app can seed it with -seedQuiz2C (the simulator cannot read Downloads).
# Usage: Scripts/seed-quiz2c.sh [simulator-udid]
set -euo pipefail
SIM="${1:-A8AFB23F-7B34-4384-9E1E-8522EA73D3BE}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONTAINER=$(xcrun simctl get_app_container "$SIM" com.markassist.MarkingAssistant data)
DEST="$CONTAINER/Documents/Quiz2C"
rm -rf "$DEST"
mkdir -p "$DEST/students"
cp "$ROOT/TestFixtures/Quiz2C/blank.pdf" "$DEST/blank.pdf"
cp "$ROOT/TestFixtures/Quiz2C/marking-scheme.pdf" "$DEST/marking-scheme.pdf"
cp "$ROOT/TestFixtures/Quiz2C/students/"*.pdf "$DEST/students/"
echo "Seeded $DEST"
