# FocusKey 自动发布与安全签名说明

## 1. 发布流水线结构

仓库通过 [`.github/workflows/release.yml`](../.github/workflows/release.yml) 实现最小权限的自动构建与发布，分为两个严格隔离的作业：

1. **`verify`（无密钥、只读权限 `contents: read`）**
   - 触发条件：向 `main` 提交 PR、手动 `workflow_dispatch` 演练，以及推送稳定标签 `vX.Y.Z`。
   - 校验 `Info.plist` 的 `CFBundleIdentifier` 与严格 `X.Y.Z` 版本号（标签触发时强制要求标签与 `CFBundleShortVersionString` 一致）。
   - 在标准 `macos-15` runner 上执行 `bash Tests/run_tests.sh`（全部更新器回归测试、真实 `--update-helper` 零副作用边界验证、原生与通用隔离构建）。
   - 运行 `python3 Tools/verify-release-assets.py --self-test`，在无密钥环境下验证草稿附件校验脚本（覆盖三附件完整且摘要一致通过、缺件失败、摘要不符失败、缺失 `digest` 拦截与回读验算）。
   - 在所有触发事件（含 PR、手动 `workflow_dispatch` 与稳定标签）下均执行无生产密钥端到端演练：调用 `Tools/package-release.sh` 构建通用 DMG，并调用 `Tools/sign-release-manifest.sh dry-run` 生成一次性内存临时 Ed25519 密钥对验证通用清单（`appCDHash == nil`）双架构生产验签全链及四类篡改拒绝，随后清理临时目录。
2. **`publish`（仅稳定 `vX.Y.Z` 标签可进入受保护 `release` 环境，`contents: write`）**
   - 仅在 `github.event_name == 'push'`、标签严格匹配 `^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$` 且 `verify` 成功后运行，PR 与手动演练绝不接触生产密钥。
   - 发布前检查远端是否已存在同标签公开 Release 或草稿 Release，存在即中止，防止重复发布或覆盖已有版本。
   - 构建 `arm64 + x86_64` 通用应用并打包兼容更新器的 `FocusKey-<version>-universal.dmg` 与 `.sha256`。
   - **最小化 Secret 暴露面**：先在无密钥步骤预编译 `ReleaseManifestTool`，再在独立最小签名步骤中仅运行预编译二进制并通过 stdin 内存管道传入 `FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY`（不落盘、不进命令行参数、不暴露给 `swiftc`/Python 等子进程），随后在无密钥步骤执行双架构生产验签与篡改负例自检。
   - 通用（`arm64 + x86_64`）镜像在构造签名原文前令 `appCDHash = nil`（因两个架构切片的 CodeDirectory 摘要不同，单一 `appCDHash` 会导致另一架构校验失败），依靠清单覆盖的整包 DMG SHA-256 与更新器挂载后同机架构切片 CDHash 内容绑定保障完整性并兼容本机已安装的 `0.7.0`；单架构 DMG 仍可签入 `appCDHash`。
   - 通过 REST API 创建 **Draft Release** 并锁定返回的唯一数字 `RELEASE_ID`，逐个上传 `.dmg`、`.manifest.json`、`.dmg.sha256`，使用独立脚本 `Tools/verify-release-assets.py` 按 `RELEASE_ID` 核验全部三个附件的状态、精确字节数与 SHA-256（若 API 未返回 `digest` 则自动回读附件计算 SHA-256，绝不跳过），全部通过后再按 `RELEASE_ID` 公开，并在公开后再次核实 `/releases/latest`、`tag` 指向提交与三附件完全一致。

## 2. 签名策略兼容性与辅助功能（AX）风险说明

- **信任锚点**：`Sources/Updater.swift` 默认内嵌 32 字节正式 Ed25519 公钥（SHA-256 指纹：`a400771a51c1e977d76250e7f0aa2968f88b5a0e8dc19149de8f886529e338e7`），私钥仅保存在维护者本机 macOS 登录钥匙串（`com.geekmai.focuskey.release-ed25519` / `release-signing-key`）以及受保护的 GitHub `release` 环境 Secret 中。
- **本机 `Apple Development` vs CI 临时签名（`SIGN_ID=-`）**：
  - 维护者本机开发构建默认沿用 `Apple Development` 证书，CI 在未配置 Apple Developer ID 证书时使用临时签名（`SIGN_ID=-`）。
  - 更新器在两种构建上均解析为纯 Ed25519 信任锚点（`devIDTeam=nil`），要求下载的 DMG 具备匹配内嵌公钥的有效 `.manifest.json`（覆盖版本、文件名、DMG SHA-256、架构与最低系统版本；单架构包额外覆盖 `appCDHash`，通用包令 `appCDHash=nil` 并通过挂载后本机架构切片 CDHash 内容绑定兼容双架构与已装 `0.7.0`），通过严格代码签名与内容绑定核验后才允许原地原子替换。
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
