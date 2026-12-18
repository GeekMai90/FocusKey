# FocusKey 自动发布与安全签名说明

## 1. 发布流水线结构

仓库通过 [`.github/workflows/release.yml`](../.github/workflows/release.yml) 实现最小权限的自动构建与发布，分为两个严格隔离的作业：

1. **`verify`（无密钥、只读权限 `contents: read`）**
   - 触发条件：向 `main` 提交 PR、手动 `workflow_dispatch` 演练，以及推送稳定标签 `vX.Y.Z`。
   - 校验 `Info.plist` 的 `CFBundleIdentifier` 与严格 `X.Y.Z` 版本号（标签触发时强制要求标签与 `CFBundleShortVersionString` 一致）。
   - 在标准 `macos-15` runner 上执行 `bash Tests/run_tests.sh`（全部更新器回归测试、真实 `--update-helper` 零副作用边界验证、原生与通用隔离构建）。
   - 在 PR 与手动 `workflow_dispatch` 中执行无生产密钥端到端演练：调用 `Tools/package-release.sh` 构建通用 DMG，并调用 `Tools/sign-release-manifest.sh dry-run` 生成一次性内存临时 Ed25519 密钥对验证签名、生产验签全链及三类篡改拒绝，随后清理临时目录。
2. **`publish`（仅稳定 `vX.Y.Z` 标签可进入受保护 `release` 环境，`contents: write`）**
   - 仅在 `github.event_name == 'push'`、标签严格匹配 `^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$` 且 `verify` 成功后运行，PR 与手动演练绝不接触生产密钥。
   - 发布前检查远端是否已存在同标签公开 Release 或草稿 Release，存在即中止，防止重复发布或覆盖已有版本。
   - 构建 `arm64 + x86_64` 通用应用并打包兼容更新器的 `FocusKey-<version>-universal.dmg` 与 `.sha256`。
   - 通过内存管道（stdin）向 `Tools/sign-release-manifest.sh sign --key-stdin` 传入受保护环境密钥 `FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY`（不落盘、不进命令行参数、不回显日志），校验派生公钥与 `Sources/Updater.swift` 内嵌正式公钥一致后签发 `FocusKey-<version>-universal.manifest.json`，再以生产验签逻辑做正例与篡改负例双重自检。
   - 先创建 **Draft Release** 上传 `.dmg`、`.manifest.json`、`.dmg.sha256` 全部产物，经 GitHub API 逐一核验附件上传状态、精确字节数与 DMG 摘要后，再公开为 Latest Release。

## 2. 签名策略兼容性与辅助功能（AX）风险说明

- **信任锚点**：`Sources/Updater.swift` 默认内嵌 32 字节正式 Ed25519 公钥（SHA-256 指纹：`a400771a51c1e977d76250e7f0aa2968f88b5a0e8dc19149de8f886529e338e7`），私钥仅保存在维护者本机 macOS 登录钥匙串（`com.geekmai.focuskey.release-ed25519` / `release-signing-key`）以及受保护的 GitHub `release` 环境 Secret 中。
- **本机 `Apple Development` vs CI 临时签名（`SIGN_ID=-`）**：
  - 维护者本机开发构建默认沿用 `Apple Development` 证书，CI 在未配置 Apple Developer ID 证书时使用临时签名（`SIGN_ID=-`）。
  - 更新器在两种构建上均解析为纯 Ed25519 信任锚点（`devIDTeam=nil`），要求下载的 DMG 具备匹配内嵌公钥的有效 `.manifest.json`（覆盖版本、文件名、DMG SHA-256、架构、最低系统版本与 `appCDHash`），并通过严格代码签名与内容绑定核验后才允许原地原子替换。
  - **辅助功能（AX）授权风险**：由于临时签名每次构建的 CDHash 不同（且与本机 `Apple Development` 签名身份不同），从本机签名版切换到 CI 临时签名版、或跨临时签名版本升级后，macOS TCC 可能会使原有辅助功能授权失效。若自动聚焦或键盘增强未生效，请在「系统设置 → 隐私与安全性 → 辅助功能」中移除或取消勾选后重新勾选 FocusKey。
  - **未来接入 Developer ID（可选）**：若后续在 `release` 环境补充 `APPLE_SIGNING_CERT_P12`、`APPLE_SIGNING_CERT_PASSWORD` 与 `APPLE_SIGNING_IDENTITY`，流水线会自动使用临时钥匙串签名并清理；接入公证（notarytool）前，CI 产物仍属未公证构建，浏览器手动下载首次打开需按 Apple 说明放行。

## 3. GitHub 端配置与日常发布步骤

1. **检查或一次性配置受保护环境与 Secret**：
   - 只读检查：`bash Tools/setup-github-release.sh --check`
   - 一次性配置：`bash Tools/setup-github-release.sh --apply`（创建仅允许 `v*.*.*` 标签部署的 `release` 环境，并将登录钥匙串中的正式 Ed25519 私钥经内存管道加密写入 `FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY`）。
   - 可选加固：在 GitHub 仓库 `Settings → Environments → release` 中可进一步启用 Required reviewers 人工审批。
2. **发布新版本步骤**：
   1. 更新 `Info.plist` 中的 `CFBundleShortVersionString`（如 `0.8.0`）与递增 `CFBundleVersion`（如 `11`），同步更新 `README.md` 与 `docs/releases/vX.Y.Z.md`。
   2. 本地运行 `bash Tests/run_tests.sh` 确认回归测试与隔离构建全部通过。
   3. 提交并通过 PR 合并到 `main`（PR 自动运行无密钥 `verify` 作业）。
   4. 在合并后的 `main` 提交上创建并推送稳定标签：`git tag vX.Y.Z && git push origin vX.Y.Z`。
   5. 流水线自动完成测试、通用打包、Ed25519 清单签发验签、草稿核验并公开 Release。
