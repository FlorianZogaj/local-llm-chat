#!/bin/bash
# Builds Qwen Chat from this folder.
#   ./build.sh          builds build/Qwen Chat.app; set APP_DEST to an absolute path to put it elsewhere
#   ./build.sh --test   builds Test.app with the self-test added, then runs it (needs both models installed)
set -euo pipefail
cd "$(dirname "$0")"

testing=false
if [[ "${1:-}" == "--test" ]]; then testing=true; fi

if $testing; then
  dest="$PWD/Test.app"
  flags=(-DTESTING)
else
  dest="${APP_DEST:-$PWD/build/Qwen Chat.app}"
  flags=()
fi
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
cp Info.plist "$dest/Contents/"
cp index.html app.js app.css QwenChat.icns "$dest/Contents/Resources"
if $testing; then
  cat test.js >> "$dest/Contents/Resources/app.js"
fi
swiftc -parse-as-library -swift-version 5 -module-cache-path "$PWD/.swiftcache" \
  -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit \
  Chat.swift -o "$dest/Contents/MacOS/QwenChat" ${flags[@]+"${flags[@]}"}
codesign --force --sign - --identifier local.offline.QwenChat9B "$dest"
codesign --verify --deep --strict "$dest"
echo "Built $dest"
if $testing; then
  "$dest/Contents/MacOS/QwenChat"
fi
