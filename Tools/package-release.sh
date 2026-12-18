#!/bin/bash
# [INPUT]: Sources/*.swift、Info.plist、FocusKey.icns、build.sh，可选 --expected-version、--output-dir、--isolated
# [OUTPUT]: 通用 FocusKey.app、兼容更新器的 FocusKey-<version>-universal.dmg 与 .sha256 校验文件
# [POS]: 本地与 GitHub Actions 共用的通用打包脚本，不触碰 /Applications/FocusKey.app
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXPECTED_VERSION=""
OUTPUT_DIR="$REPO_ROOT/build"
ISOLATED=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --expected-version)
            EXPECTED_VERSION="${2:?missing value for --expected-version}"
            shift 2
            ;;
        --output-dir)
            OUTPUT_DIR="${2:?missing value for --output-dir}"
            shift 2
            ;;
        --isolated)
            ISOLATED=1
            shift
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

PLIST="$REPO_ROOT/Info.plist"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"

if [[ "$BUNDLE_ID" != "com.geekmai.focuskey" ]]; then
    echo "ERROR: Unexpected CFBundleIdentifier: $BUNDLE_ID" >&2
    exit 1
fi
if [[ ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    echo "ERROR: CFBundleShortVersionString is not strict X.Y.Z: $VERSION" >&2
    exit 1
fi
if [[ -n "$EXPECTED_VERSION" && "$VERSION" != "$EXPECTED_VERSION" ]]; then
    echo "ERROR: Info.plist version ($VERSION) does not match expected version ($EXPECTED_VERSION)" >&2
    exit 1
fi

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/focuskey-pkg.XXXXXX")"
trap 'rm -rf "$TMP_WORK"' EXIT

if [[ "$ISOLATED" -eq 1 ]]; then
    BUILD_ROOT="$TMP_WORK/src"
    mkdir -p "$BUILD_ROOT"
    cp -R "$REPO_ROOT/Sources" "$REPO_ROOT/Info.plist" "$REPO_ROOT/FocusKey.icns" "$REPO_ROOT/build.sh" "$BUILD_ROOT/"
else
    BUILD_ROOT="$REPO_ROOT"
fi

echo "==> Building universal FocusKey $VERSION ($BUILD_NUM), min macOS $MIN_OS"
(cd "$BUILD_ROOT" && UNIVERSAL=1 bash build.sh)

APP_BUNDLE="$BUILD_ROOT/build/FocusKey.app"
codesign --verify --deep --strict "$APP_BUNDLE"

ARCH_INFO="$(lipo -info "$APP_BUNDLE/Contents/MacOS/FocusKey")"
echo "    $ARCH_INFO"
if [[ "$ARCH_INFO" != *"arm64"* || "$ARCH_INFO" != *"x86_64"* ]]; then
    echo "ERROR: Built binary is not universal (arm64 + x86_64): $ARCH_INFO" >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"
DMG_STAGE="$TMP_WORK/dmg-stage"
mkdir -p "$DMG_STAGE"
ditto "$APP_BUNDLE" "$DMG_STAGE/FocusKey.app"
ln -s /Applications "$DMG_STAGE/Applications"

DMG_NAME="FocusKey-${VERSION}-universal.dmg"
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
SHA_PATH="$OUTPUT_DIR/${DMG_NAME}.sha256"

rm -f "$DMG_PATH" "$SHA_PATH"
hdiutil create -volname "FocusKey ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null

SHA256_HEX="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
printf '%s  %s\n' "$SHA256_HEX" "$DMG_NAME" > "$SHA_PATH"

echo "==> Packaged:"
echo "    DMG: $DMG_PATH"
echo "    SHA-256: $SHA256_HEX"
echo "    SHA file: $SHA_PATH"
