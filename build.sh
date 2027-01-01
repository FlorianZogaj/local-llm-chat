#!/bin/bash
set -euo pipefail
dest="$PWD/outputs/Qwen Chat.app"
if [[ "$#" != 0 ]]; then
  dest="$PWD/work/qchat/Test.app"
  mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
fi
cp work/qchat/Info.plist "$dest/Contents/"
cp work/qchat/{index.html,app.js,app.css,QwenChat.icns} "$dest/Contents/Resources"
if [[ "$#" != 0 ]]; then
  cat work/qchat/test.js >> "$dest/Contents/Resources/app.js"
fi
swiftc -parse-as-library -swift-version 5 -module-cache-path "$PWD/work/swiftcache" -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit work/qchat/Chat.swift -o "$dest/Contents/MacOS/QwenChat" "$@"
codesign --force --sign - --identifier local.offline.QwenChat9B "$dest"
codesign --verify --deep --strict "$dest"
