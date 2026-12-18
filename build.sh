#!/bin/bash
# [INPUT]: macOS SDK、Sources、Info.plist、FocusKey.icns，签名优先使用 SIGN_ID 或本机 build/sign-id
# [OUTPUT]: build/FocusKey.app
# [POS]: 构建本机独立应用，不修改已安装版本
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu
cd "$(dirname "$0")"
app=build/FocusKey.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp FocusKey.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -O -Xlinker -dead_strip -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/FocusKey"
strip -x "$app/Contents/MacOS/FocusKey"
if [[ -z "${SIGN_ID:-}" && -s build/sign-id ]]; then
    SIGN_ID=$(<build/sign-id)
fi
codesign --force --sign "${SIGN_ID:--}" "$app"
