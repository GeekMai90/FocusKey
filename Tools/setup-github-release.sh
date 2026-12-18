#!/bin/bash
# [INPUT]: 本地登录钥匙串中的 FocusKey 正式 Ed25519 私钥、Sources/Updater.swift 内嵌公钥与 gh 登录态
# [OUTPUT]: 完整预检（对 API/权限异常硬失败，绝不把错误当空值）或一次性安全配置 GitHub release 环境与加密 Secret（不删除已有保护策略、不静默覆盖已有 Secret）
# [POS]: 一次性运维辅助脚本，默认只读 --check；仅显式传 --apply 时在全部预检通过后执行远端配置
# [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
set -eu

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="GeekMai90/FocusKey"
ENV_NAME="release"
SECRET_NAME="FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY"
TAG_PATTERN="v*.*.*"
MODE="check"
FORCE_ROTATE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) MODE="check"; shift ;;
        --apply) MODE="apply"; shift ;;
        --force-rotate) FORCE_ROTATE=1; shift ;;
        *)
            echo "Usage: $0 [--check | --apply [--force-rotate]]" >&2
            exit 2
            ;;
    esac
done

echo "==> 1. Verifying gh authentication and admin permission on $REPO"
gh auth status >/dev/null
REPO_META="$(gh api "repos/$REPO" --jq '{full_name, default_branch, admin: .permissions.admin}')"
echo "    $REPO_META"
IS_ADMIN="$(gh api "repos/$REPO" --jq '.permissions.admin')"
if [[ "$IS_ADMIN" != "true" ]]; then
    echo "ERROR: Current gh account does not have admin permission on $REPO" >&2
    exit 1
fi

echo "==> 2. Checking embedded Ed25519 public key and local login Keychain match"
PUB_INFO="$(bash "$REPO_ROOT/Tools/sign-release-manifest.sh" fingerprint)"
echo "$PUB_INFO" | sed 's/^/    /'

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/focuskey-setup.XXXXXX")"
trap 'rm -rf "$TMP_WORK"' EXIT

cat > "$TMP_WORK/KeychainTool.swift" <<'EOF'
import CryptoKit
import Foundation
import Security

@main
struct KeychainTool {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let mode = args.first else { exit(2) }

        guard let embeddedB64 = PublisherTrustPolicy.default.releasePublicKeyBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
              let embeddedPub = Data(base64Encoded: embeddedB64),
              embeddedPub.count == 32 else {
            fputs("ERROR: Embedded public key missing or invalid\n", stderr)
            exit(1)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.geekmai.focuskey.release-ed25519",
            kSecAttrAccount as String: "release-signing-key",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let rawData = item as? Data else {
            fputs("ERROR: Failed to read Ed25519 key from login Keychain (OSStatus=\(status))\n", stderr)
            exit(1)
        }

        let key32: Data
        if rawData.count == 32 {
            key32 = rawData
        } else if let text = String(data: rawData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let decoded = Data(base64Encoded: text), decoded.count == 32 {
            key32 = decoded
        } else {
            fputs("ERROR: Invalid key data format in Keychain\n", stderr)
            exit(1)
        }

        guard let priv = try? Curve25519.Signing.PrivateKey(rawRepresentation: key32),
              priv.publicKey.rawRepresentation == embeddedPub else {
            fputs("ERROR: Keychain private key does NOT match embedded public key\n", stderr)
            exit(1)
        }

        let fp = SHA256.hash(data: priv.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
        if mode == "verify" {
            print("    Keychain private key verified against embedded public key SHA-256: \(fp)")
            return
        }
        guard mode == "upload", args.count >= 5 else { exit(2) }
        let ghPath = args[1]
        let repo = args[2]
        let envName = args[3]
        let secretName = args[4]

        // 直接通过内存管道直送 gh secret set stdin，私钥不落盘、不入命令行参数、不回显。
        let payload = Data(key32.base64EncodedString().utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ghPath)
        proc.arguments = ["secret", "set", secretName, "--repo", repo, "--env", envName]
        let pipe = Pipe()
        proc.standardInput = pipe
        do {
            try proc.run()
            pipe.fileHandleForWriting.write(payload)
            try? pipe.fileHandleForWriting.close()
            proc.waitUntilExit()
        } catch {
            fputs("ERROR: Failed to invoke gh secret set: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        guard proc.terminationStatus == 0 else {
            fputs("ERROR: gh secret set failed with status \(proc.terminationStatus)\n", stderr)
            exit(1)
        }
        print("    Uploaded encrypted environment secret '\(secretName)' to \(repo) [env:\(envName)] (pub SHA-256: \(fp))")
    }
}
EOF

xcrun swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macosx26.0" \
    -parse-as-library \
    "$REPO_ROOT/Sources/Updater.swift" \
    "$TMP_WORK/KeychainTool.swift" \
    -o "$TMP_WORK/KeychainTool"

"$TMP_WORK/KeychainTool" verify

echo "==> 3. Pre-flight check of GitHub Environment '$ENV_NAME' and Secret '$SECRET_NAME' (hard-fail on API errors)"
ENV_BODY="$TMP_WORK/env.json"
ENV_ERR="$TMP_WORK/env.err"
set +e
gh api "repos/$REPO/environments/$ENV_NAME" > "$ENV_BODY" 2> "$ENV_ERR"
ENV_RC=$?
set -e

ENV_EXISTS=0
HAS_CUSTOM_POLICY=0
HAS_TAG_POLICY=0
SECRET_META=""

if [[ "$ENV_RC" -eq 0 ]]; then
    ENV_EXISTS=1
    echo "    Environment '$ENV_NAME' exists:"
    python3 - "$ENV_BODY" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print("      deployment_branch_policy:", d.get("deployment_branch_policy"))
print("      protection_rules:", len(d.get("protection_rules", [])))
PY
    HAS_CUSTOM_POLICY="$(python3 - "$ENV_BODY" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
p = d.get("deployment_branch_policy") or {}
print("1" if p.get("custom_branch_policies") is True and p.get("protected_branches") is False else "0")
PY
)"

    # 硬失败查询已有部署策略与 Secret 列表，绝不把 API/权限异常当作空值！
    POLICIES_JSON="$(gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies")"
    echo "      tag/branch policies: $(printf '%s' "$POLICIES_JSON" | python3 -c 'import json,sys; print([{"name":p["name"],"type":p["type"]} for p in json.load(sys.stdin).get("branch_policies",[])])')"
    HAS_TAG_POLICY="$(printf '%s' "$POLICIES_JSON" | python3 -c 'import json,sys; ps=json.load(sys.stdin).get("branch_policies",[]); print("1" if any(p.get("type")=="tag" and p.get("name")==sys.argv[1] for p in ps) else "0")' "$TAG_PATTERN")"

    SECRETS_JSON="$(gh api "repos/$REPO/environments/$ENV_NAME/secrets")"
    SECRET_META="$(printf '%s' "$SECRETS_JSON" | python3 -c 'import json,sys; ss=[s for s in json.load(sys.stdin).get("secrets",[]) if s.get("name")==sys.argv[1]]; print(json.dumps({k:ss[0][k] for k in ("name","created_at","updated_at")}) if ss else "")' "$SECRET_NAME")"
    if [[ -n "$SECRET_META" ]]; then
        echo "      secret metadata: $SECRET_META"
    else
        echo "      secret '$SECRET_NAME': NOT SET"
    fi
else
    if grep -q "404" "$ENV_ERR"; then
        echo "    Environment '$ENV_NAME': NOT CREATED YET (HTTP 404)"
    else
        echo "ERROR: Failed to query GitHub Environment '$ENV_NAME' (rc=$ENV_RC):" >&2
        cat "$ENV_ERR" >&2
        exit 1
    fi
fi

if [[ "$MODE" == "check" ]]; then
    echo "==> Read-only check complete. Run with --apply to configure environment and upload Secret."
    exit 0
fi

# 严禁在确认 Secret 状态前修改环境或删除已有保护策略！
if [[ -n "$SECRET_META" && "$FORCE_ROTATE" -ne 1 ]]; then
    echo "ERROR: Secret '$SECRET_NAME' already exists in environment '$ENV_NAME' ($SECRET_META). Refusing to overwrite or modify environment without --force-rotate." >&2
    exit 1
fi

echo "==> 4. Ensuring protected GitHub Environment '$ENV_NAME' without deleting existing protection rules"
if [[ "$ENV_EXISTS" -eq 0 ]]; then
    gh api --method PUT "repos/$REPO/environments/$ENV_NAME" \
        --input - >/dev/null <<'EOF'
{
  "deployment_branch_policy": {
    "protected_branches": false,
    "custom_branch_policies": true
  }
}
EOF
    gh api --method POST "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" \
        -f name="$TAG_PATTERN" \
        -f type="tag" >/dev/null
else
    if [[ "$HAS_CUSTOM_POLICY" -ne 1 ]]; then
        echo "ERROR: Existing environment '$ENV_NAME' does not use custom_branch_policies=true (protected_branches=false). Refusing to overwrite existing environment protection rules automatically; please adjust it manually in GitHub Settings." >&2
        exit 1
    fi
    if [[ "$HAS_TAG_POLICY" -ne 1 ]]; then
        gh api --method POST "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" \
            -f name="$TAG_PATTERN" \
            -f type="tag" >/dev/null
    fi
fi

echo "==> 5. Piping Ed25519 private key directly from login Keychain to GitHub encrypted Secret (no disk, no stdout)"
GH_BIN="$(command -v gh)"
"$TMP_WORK/KeychainTool" upload "$GH_BIN" "$REPO" "$ENV_NAME" "$SECRET_NAME"

echo "==> 6. Verifying remote environment protection and secret metadata (values cannot be read back)"
gh api "repos/$REPO/environments/$ENV_NAME" --jq '{name, deployment_branch_policy}'
gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '.branch_policies | map({name, type})'
gh api "repos/$REPO/environments/$ENV_NAME/secrets" --jq ".secrets[] | select(.name == \"$SECRET_NAME\") | {name, created_at, updated_at}"
