#!/bin/bash
# [INPUT]: macOS SDK、Sources、Info.plist、FocusKey.icns，签名优先使用 SIGN_ID 或本机 build/sign-id，可选 UNIVERSAL=1 构建通用二进制
# [OUTPUT]: build/FocusKey.app
# [POS]: 构建本机或通用独立应用，不修改已安装版本
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu
cd "$(dirname "$0")"
app=build/FocusKey.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp FocusKey.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    xcrun swiftc -swift-version 5 -target "arm64-apple-macosx26.0" -O -Xlinker -dead_strip -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/FocusKey.arm64"
    xcrun swiftc -swift-version 5 -target "x86_64-apple-macosx26.0" -O -Xlinker -dead_strip -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/FocusKey.x86_64"
    lipo -create "$app/Contents/MacOS/FocusKey.arm64" "$app/Contents/MacOS/FocusKey.x86_64" -output "$app/Contents/MacOS/FocusKey"
    rm -f "$app/Contents/MacOS/FocusKey.arm64" "$app/Contents/MacOS/FocusKey.x86_64"
else
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx26.0" -O -Xlinker -dead_strip -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/FocusKey"
fi
strip -x "$app/Contents/MacOS/FocusKey"
if [[ -z "${SIGN_ID:-}" && -s build/sign-id ]]; then
    SIGN_ID=$(<build/sign-id)
fi
sign_args=(--force --sign "${SIGN_ID:--}")
if [[ "${SIGN_ID:-}" == "Developer ID Application"* ]]; then
    sign_args+=(--options runtime --timestamp)
fi
codesign "${sign_args[@]}" "$app"
