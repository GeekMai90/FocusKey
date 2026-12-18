#!/bin/bash
# [INPUT]: Sources/Updater.swift、Tools/ReleaseManifestTool.swift 与命令行参数（sign/verify/fingerprint）
# [OUTPUT]: 临时编译并执行本地发布清单签名与验签工具，不修改主应用或暴露私钥
# [POS]: 维护者本地发布工具包装脚本，可复用生成匹配生产验签格式的 .manifest.json
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/focuskey-manifest-tool.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

xcrun swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macosx14.0" \
    -parse-as-library \
    "$REPO_ROOT/Sources/Updater.swift" \
    "$REPO_ROOT/Tools/ReleaseManifestTool.swift" \
    -o "$TMP_DIR/ReleaseManifestTool"

"$TMP_DIR/ReleaseManifestTool" "$@"
