#!/bin/bash
# [INPUT]: Sources/*.swift 与 Tests 下的按键显示、显示桌面和更新器测试
# [OUTPUT]: 在临时目录运行按键显示、显示桌面与全量更新器回归测试、原生与通用隔离构建，以及真实编译产物的 --update-helper 边界隔离实测
# [POS]: 独立验证脚本，不修改当前工作区 build/、已安装 /Applications/FocusKey.app、运行实例、用户偏好或 ~/Downloads
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/focuskey-verify.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx26.0" \
    "$REPO_ROOT/Sources/ShowDesktop.swift" "$REPO_ROOT/Tests/ShowDesktopTests.swift" \
    -o "$TMP_DIR/ShowDesktopTests"
"$TMP_DIR/ShowDesktopTests"

xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx26.0" \
    "$REPO_ROOT/Sources/ScreenKeyDisplay.swift" "$REPO_ROOT/Sources/ScreenKeyOverlay.swift" \
    "$REPO_ROOT/Tests/ScreenKeyGestureTests.swift" -o "$TMP_DIR/ScreenKeyGestureTests"
"$TMP_DIR/ScreenKeyGestureTests"

echo "==> 1. Compiling and running Updater regression tests in $TMP_DIR"
xcrun swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macosx26.0" \
    -parse-as-library \
    "$REPO_ROOT/Sources/Updater.swift" \
    "$REPO_ROOT/Tests/UpdaterTests.swift" \
    -o "$TMP_DIR/UpdaterTests"
codesign --force --sign - "$TMP_DIR/UpdaterTests"
"$TMP_DIR/UpdaterTests"

echo "==> 2. Verifying isolated native build (SIGN_ID=-)"
ISO_NATIVE="$TMP_DIR/iso-native"
mkdir -p "$ISO_NATIVE"
cp -R "$REPO_ROOT/Sources" "$REPO_ROOT/Info.plist" "$REPO_ROOT/FocusKey.icns" "$REPO_ROOT/build.sh" "$ISO_NATIVE/"
(cd "$ISO_NATIVE" && SIGN_ID=- bash build.sh)
codesign --verify --deep --strict "$ISO_NATIVE/build/FocusKey.app"
lipo -info "$ISO_NATIVE/build/FocusKey.app/Contents/MacOS/FocusKey"

echo "==> 3. Verifying real compiled FocusKey --update-helper CLI security boundaries (isolated)"
TEST_SUITE_ID="com.geekmai.focuskey.helpertest.$$"
HELPER_DIR="$TMP_DIR/helper-sandbox"
mkdir -p "$HELPER_DIR"
HELPER_APP="$HELPER_DIR/FocusKey.app"
ditto "$ISO_NATIVE/build/FocusKey.app" "$HELPER_APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TEST_SUITE_ID" "$HELPER_APP/Contents/Info.plist"
codesign --force --sign - "$HELPER_APP"
HELPER_BIN="$HELPER_APP/Contents/MacOS/FocusKey"
PROTECTED_DIR="$TMP_DIR/user-precious-dir"
mkdir -p "$PROTECTED_DIR"
printf 'keep-intact' > "$PROTECTED_DIR/secret.txt"
trap 'defaults delete "$TEST_SUITE_ID" 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT

# 3a) 计划文件位于受控目录外且指向任意 workDir -> helper 必须拒绝且绝不删除 PROTECTED_DIR
ROGUE_PLAN="$TMP_DIR/rogue-plan.json"
cat > "$ROGUE_PLAN" <<EOF
{
  "targetAppPath": "$HELPER_APP",
  "stagedAppPath": "$HELPER_DIR/.FocusKey-update-fake/FocusKey.app",
  "stagingDirPath": "$HELPER_DIR/.FocusKey-update-fake",
  "workDirPath": "$PROTECTED_DIR",
  "expectedBundleID": "$TEST_SUITE_ID",
  "expectedOldExecutablePath": "$HELPER_BIN",
  "expectedOldCDHashBase64": null,
  "expectedNewVersion": "0.9.0",
  "parentPID": 0,
  "settingsPID": 0,
  "confirmTimeoutSeconds": 0.5,
  "stabilityWindowSeconds": 0.1
}
EOF
set +e
"$HELPER_BIN" --update-helper --plan "$ROGUE_PLAN"
RC_ROGUE=$?
set -e
test "$RC_ROGUE" -eq 3
test "$(cat "$PROTECTED_DIR/secret.txt")" = "keep-intact"
echo "    3a) Rogue external plan rejected with rc=$RC_ROGUE and protected dir intact"

# 3b) 计划在同级受控目录内，但 settingsPID=当前 shell (非 FocusKey) 且尝试攻击无关 /bin/sleep -> helper 必须零副作用拒绝（不发 SIGTERM、不删暂存目录、不写偏好）
STAGE_DIR="$HELPER_DIR/.FocusKey-update-cli-test"
mkdir -m 0700 -p "$STAGE_DIR/FocusKey.app"
printf 'keep-staged-backup' > "$STAGE_DIR/FocusKey.app/marker.txt"
/bin/sleep 15 &
SLEEP_PID=$!
trap 'kill "$SLEEP_PID" 2>/dev/null || true; defaults delete "$TEST_SUITE_ID" 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT
VALID_LOC_PLAN="$STAGE_DIR/plan.json"
cat > "$VALID_LOC_PLAN" <<EOF
{
  "targetAppPath": "$HELPER_APP",
  "stagedAppPath": "$STAGE_DIR/FocusKey.app",
  "stagingDirPath": "$STAGE_DIR",
  "workDirPath": "",
  "expectedBundleID": "$TEST_SUITE_ID",
  "expectedOldExecutablePath": "$HELPER_BIN",
  "expectedOldCDHashBase64": null,
  "expectedNewVersion": "0.9.0",
  "parentPID": $SLEEP_PID,
  "settingsPID": $$,
  "confirmTimeoutSeconds": 0.5,
  "stabilityWindowSeconds": 0.1
}
EOF
chmod 0600 "$VALID_LOC_PLAN"
set +e
"$HELPER_BIN" --update-helper --plan "$VALID_LOC_PLAN"
RC_UNVERIFIED=$?
defaults read "$TEST_SUITE_ID" updater.lastSwapFailure >/dev/null 2>&1
PREF_EXISTS=$?
set -e
test "$RC_UNVERIFIED" -eq 3
test "$PREF_EXISTS" -ne 0
test "$(cat "$STAGE_DIR/FocusKey.app/marker.txt")" = "keep-staged-backup"
test -f "$VALID_LOC_PLAN"
kill -0 "$SLEEP_PID"
kill "$SLEEP_PID" 2>/dev/null || true
wait "$SLEEP_PID" 2>/dev/null || true
codesign --verify --deep --strict "$HELPER_APP"
echo "    3b) Real helper rejected non-FocusKey caller with rc=$RC_UNVERIFIED, zero cleanup, zero prefs write, sleep untouched"

echo "==> 4. Verifying isolated universal build (UNIVERSAL=1 SIGN_ID=-)"
ISO_UNI="$TMP_DIR/iso-universal"
mkdir -p "$ISO_UNI"
cp -R "$REPO_ROOT/Sources" "$REPO_ROOT/Info.plist" "$REPO_ROOT/FocusKey.icns" "$REPO_ROOT/build.sh" "$ISO_UNI/"
(cd "$ISO_UNI" && UNIVERSAL=1 SIGN_ID=- bash build.sh)
codesign --verify --deep --strict "$ISO_UNI/build/FocusKey.app"
lipo -info "$ISO_UNI/build/FocusKey.app/Contents/MacOS/FocusKey"

echo "==> All isolated builds, real helper checks, and regression tests passed!"
