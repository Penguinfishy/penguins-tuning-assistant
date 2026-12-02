#!/bin/bash
# ──────────────────────────────────────────────────────────────
#  Penguins Tuning Assistant · Create to Install
#  Double-click this file. It opens Terminal, asks you to confirm,
#  builds the app on YOUR Mac, then tells you to open the installer
#  (.pkg) it made in the "build" folder.
#
#  Why build it yourself? An app built on your own Mac isn't
#  quarantined, so macOS opens it without the "unidentified
#  developer" block. (Prebuilt downloads need a one-time approval
#  in System Settings → Privacy & Security → Open Anyway.)
# ──────────────────────────────────────────────────────────────
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

clear
echo ""
echo "   🐧  Penguins Tuning Assistant: build & install"
echo ""
echo "   This will build the app from the source in:"
echo "     $HERE"
echo ""
echo "   It needs Apple's free Command Line Tools. If they're missing,"
echo "   macOS will offer to install them first."
echo ""
echo "   After you install and open the app once, it will offer to move"
echo "   this source folder to the Trash (the source stays on GitHub)."
echo ""
read -r -p "   Build it now? [y/N] " answer
if [[ ! "$answer" =~ ^[Yy]$ ]]; then
  echo "   OK, nothing was done."
  exit 0
fi

if ! xcode-select -p >/dev/null 2>&1; then
  echo ""
  echo "   Installing Apple's Command Line Tools (a macOS window will open)."
  echo "   When it finishes, double-click this file again."
  xcode-select --install || true
  exit 1
fi

# Marker so the app can later confirm this exact folder is its build source.
MARKER="$(uuidgen)"
printf '%s' "$MARKER" > "$HERE/.penguins-source-root"
export PTA_BUILD_ORIGIN="{\"sourceFolder\":\"$HERE\",\"marker\":\"$MARKER\",\"builtAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}"

echo ""
echo "   Building… (the first build takes a few minutes)"
echo ""
"$HERE/Scripts/build-app.sh" --pkg

echo ""
echo "   ✅  Done! The installer was created in the \"build\" folder:"
echo "       $HERE/build/PenguinsTuningAssistant.pkg"
echo ""
echo "   👉  Open the .pkg to install Penguins Tuning Assistant into Applications."
echo ""
open -R "$HERE/build/PenguinsTuningAssistant.pkg" || true
read -r -p "   Press Return to close this window. " _
