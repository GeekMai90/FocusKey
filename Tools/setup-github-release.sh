#!/bin/bash
# [INPUT]: 本地登录钥匙串中的 FocusKey 正式 Ed25519 私钥、Sources/Updater.swift 内嵌公钥与 gh 登录态
# [OUTPUT]: 检查或一次性配置 GitHub 受保护 release 环境（限定 v*.*.* 标签）与加密 Secret（零明文落盘/零输出）
# [POS]: 一次性运维辅助脚本，默认只读 --check；仅显式传 --apply 时执行远端环境与 Secret 配置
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

echo "==> 1. Verifying gh authentication and repository ($REPO)"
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

echo "==> 3. Checking remote GitHub Environment '$ENV_NAME' and Secret '$SECRET_NAME'"
set +e
ENV_JSON="$(gh api "repos/$REPO/environments/$ENV_NAME" 2>/dev/null)"
ENV_RC=$?
set -e

if [[ "$ENV_RC" -eq 0 ]]; then
    echo "    Environment '$ENV_NAME' exists:"
    printf '%s\n' "$ENV_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("      deployment_branch_policy:", d.get("deployment_branch_policy"))'
    POLICIES="$(gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '.branch_policies | map({name, type})' 2>/dev/null || echo '[]')"
    echo "      tag/branch policies: $POLICIES"
    SECRET_META="$(gh api "repos/$REPO/environments/$ENV_NAME/secrets" --jq ".secrets[] | select(.name == \"$SECRET_NAME\") | {name, created_at, updated_at}" 2>/dev/null || true)"
    if [[ -n "$SECRET_META" ]]; then
        echo "      secret metadata: $SECRET_META"
    else
        echo "      secret '$SECRET_NAME': NOT SET"
    fi
else
    echo "    Environment '$ENV_NAME': NOT CREATED YET"
    SECRET_META=""
fi

if [[ "$MODE" == "check" ]]; then
    echo "==> Read-only check complete. Run with --apply to configure environment and upload Secret."
    exit 0
fi

echo "==> 4. Creating/updating protected GitHub Environment '$ENV_NAME' (tag policy: $TAG_PATTERN)"
gh api --method PUT "repos/$REPO/environments/$ENV_NAME" \
    --input - >/dev/null <<'EOF'
{
  "deployment_branch_policy": {
    "protected_branches": false,
    "custom_branch_policies": true
  }
}
EOF

EXISTING_POLICIES="$(gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '.branch_policies[] | "\(.id) \(.type) \(.name)"' 2>/dev/null || true)"
HAS_TAG_POLICY=0
while IFS=' ' read -r pid ptype pname; do
    [[ -z "$pid" ]] && continue
    if [[ "$ptype" == "tag" && "$pname" == "$TAG_PATTERN" ]]; then
        HAS_TAG_POLICY=1
    else
        echo "    Removing non-matching deployment policy id=$pid ($ptype $pname)"
        gh api --method DELETE "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies/$pid" >/dev/null
    fi
done <<< "$EXISTING_POLICIES"

if [[ "$HAS_TAG_POLICY" -eq 0 ]]; then
    gh api --method POST "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" \
        -f name="$TAG_PATTERN" \
        -f type="tag" >/dev/null
fi

if [[ -n "$SECRET_META" && "$FORCE_ROTATE" -ne 1 ]]; then
    echo "ERROR: Secret '$SECRET_NAME' already exists in environment '$ENV_NAME'. Refusing to overwrite without --force-rotate." >&2
    exit 1
fi

echo "==> 5. Piping Ed25519 private key directly from login Keychain to GitHub encrypted Secret (no disk, no stdout)"
GH_BIN="$(command -v gh)"
TMP_UPLOADER="$(mktemp -d "${TMPDIR:-/tmp}/focuskey-sec-up.XXXXXX")"
trap 'rm -rf "$TMP_UPLOADER"' EXIT

cat > "$TMP_UPLOADER/UploadSecret.swift" <<'EOF'
import CryptoKit
import Foundation
import Security

@main
struct UploadSecret {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 5 else { exit(2) }
        let ghPath = args[1]
        let repo = args[2]
        let envName = args[3]
        let secretName = args[4]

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
        print("Verified Keychain private key matches embedded public key SHA-256: \(fp)")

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
        print("Successfully uploaded encrypted environment secret '\(secretName)' to \(repo) [env:\(envName)]")
    }
}
EOF

xcrun swiftc -swift-version 5 \
    -target "$(uname -m)-apple-macosx14.0" \
    -parse-as-library \
    "$REPO_ROOT/Sources/Updater.swift" \
    "$TMP_UPLOADER/UploadSecret.swift" \
    -o "$TMP_UPLOADER/UploadSecret"

"$TMP_UPLOADER/UploadSecret" "$GH_BIN" "$REPO" "$ENV_NAME" "$SECRET_NAME"

echo "==> 6. Verifying remote environment protection and secret metadata (values cannot be read back)"
gh api "repos/$REPO/environments/$ENV_NAME" --jq '{name, deployment_branch_policy}'
gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '.branch_policies | map({name, type})'
gh api "repos/$REPO/environments/$ENV_NAME/secrets" --jq ".secrets[] | select(.name == \"$SECRET_NAME\") | {name, created_at, updated_at}"
