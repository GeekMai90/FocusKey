# FocusKey 自动发布与安全签名说明

## 1. 发布流水线结构

仓库通过 [`.github/workflows/release.yml`](../.github/workflows/release.yml) 实现最小权限的自动构建与发布，分为两个严格隔离的作业：

1. **`verify`（无密钥、只读权限 `contents: read`）**
   - 触发条件：向 `main` 提交 PR、手动 `workflow_dispatch` 演练，以及推送稳定标签 `vX.Y.Z`。
   - 校验 `Info.plist` 的 `CFBundleIdentifier` 与严格 `X.Y.Z` 版本号（标签触发时强制要求标签与 `CFBundleShortVersionString` 一致）。
   - 在官方 `macos-26-intel` runner 上先诊断并断言 macOS 26+ SDK 与 `LSMinimumSystemVersion >= 26.0`，再执行 `bash Tests/run_tests.sh`（全部更新器回归测试、真实 `--update-helper` 零副作用边界验证、原生与通用隔离构建）。
   - 运行 `python3 Tools/verify-release-assets.py --self-test`，在无密钥环境下验证草稿附件校验脚本（覆盖三附件完整且摘要一致通过、缺件失败、摘要不符失败、缺失 `digest` 拦截与回读验算）。
   - 在所有触发事件（含 PR、手动 `workflow_dispatch` 与稳定标签）下均执行无生产密钥端到端演练：
     - 临时签名干跑：调用 `Tools/package-release.sh`（`SIGN_ID=-`）构建通用 DMG，并调用 `Tools/sign-release-manifest.sh dry-run` 生成一次性内存临时 Ed25519 密钥对验证通用清单（`appCDHash == nil`）双架构生产验签全链及四类篡改拒绝。
     - 自签名证书干净环境端到端干跑：在隔离临时目录用 `openssl` 生成一次性测试自签名代码签名证书，复用与 `publish` 相同的临时钥匙串导入（加入用户搜索列表 + `set-key-partition-list -S apple-tool:,apple:,codesign: -s`）签发通用 DMG，随后**恢复搜索列表并删除临时钥匙串**模拟未信任干净 Mac，依次验证 `codesign --verify --deep --strict`、`codesign -d -r-` 严格等于 `identifier "com.geekmai.focuskey" and certificate leaf = H"<ephemeral_sha1>"`（绝不退化为 `cdhash`），以及 `Tools/sign-release-manifest.sh dry-run` 生产更新器双架构严格验签全链。
2. **`publish`（仅稳定 `vX.Y.Z` 标签可进入受保护 `release` 环境，`contents: write`）**
   - 仅在 `github.event_name == 'push'`、标签严格匹配 `^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$` 且 `verify` 成功后运行，PR 与手动演练绝不接触生产密钥。
   - 发布前检查远端是否已存在同标签公开 Release 或草稿 Release，存在即中止，防止重复发布或覆盖已有版本。
   - **固定证书签名与严格防回退**：仅打包签名步骤接触 `APPLE_SIGNING_CERT_P12`、`APPLE_SIGNING_CERT_PASSWORD`、`APPLE_SIGNING_IDENTITY` 三项受保护环境 Secret，任意缺失或设为 `-` 均直接硬失败，严禁静默回退到临时签名；在独立临时钥匙串导入后立即删除 `.p12` 并清除敏感环境变量再构建 `arm64 + x86_64` 通用应用与 DMG；打包后立即恢复用户钥匙串搜索列表并删除临时钥匙串（`trap` 与 `if: always()` 双重兜底），随后挂载 DMG 在干净环境中验证 `codesign --verify --deep --strict` 及 `codesign -d -r-` 匹配预期 `certificate leaf = H"<sha1>"`（或 Developer ID 的 `anchor apple generic`）且不含 `cdhash`。
   - **最小化 Ed25519 Secret 暴露面**：先在无密钥步骤预编译 `ReleaseManifestTool`，再在独立最小签名步骤中仅运行预编译二进制并通过 stdin 内存管道传入 `FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY`（与代码签名证书 Secret 互不交叉，不落盘、不进命令行参数、不暴露给 `swiftc`/Python 等子进程），随后在无密钥步骤执行双架构生产验签与篡改负例自检。
   - 通用（`arm64 + x86_64`）镜像在构造签名原文前令 `appCDHash = nil`（因两个架构切片的 CodeDirectory 摘要不同，单一 `appCDHash` 会导致另一架构校验失败），依靠清单覆盖的整包 DMG SHA-256 与更新器挂载后同机架构切片 CDHash 内容绑定保障完整性并兼容旧版；单架构 DMG 仍可签入 `appCDHash`。
   - 通过 REST API 创建 **Draft Release** 并锁定返回的唯一数字 `RELEASE_ID`，逐个上传 `.dmg`、`.manifest.json`、`.dmg.sha256`，使用独立脚本 `Tools/verify-release-assets.py` 按 `RELEASE_ID` 核验全部三个附件的状态、精确字节数与 SHA-256（若 API 未返回 `digest` 则自动回读附件计算 SHA-256，绝不跳过），全部通过后再按 `RELEASE_ID` 公开，并在公开后再次核实 `/releases/latest`、`tag` 指向提交与三附件完全一致。

## 2. 签名策略兼容性与辅助功能（AX）持久化说明

- **Ed25519 发布清单信任锚点**：`Sources/Updater.swift` 默认内嵌 32 字节正式 Ed25519 公钥（SHA-256 指纹：`a400771a51c1e977d76250e7f0aa2968f88b5a0e8dc19149de8f886529e338e7`），私钥仅保存在维护者本机 macOS 登录钥匙串（`com.geekmai.focuskey.release-ed25519` / `release-signing-key`）以及受保护的 GitHub `release` 环境 Secret 中。
- **固定 20 年自签名代码签名证书（自 `v0.8.1` 起启用）**：
  - 正式发布包由专用 2048-bit RSA 自签名代码签名证书签发：
    - Subject：`CN=FocusKey Release Code Signing`
    - 有效期：`2026-12-18` 至 `2046-12-13`（7300 天）
    - SHA-1 指纹：`23997C9C3CE745AC73838DD2B6870B743785B492`
    - 扩展字段：`keyUsage = critical, digitalSignature`、`extendedKeyUsage = critical, codeSigning`、`subjectKeyIdentifier = hash`（省略 `basicConstraints`，使 `codesign` 自动生成标准 `designated => identifier "com.geekmai.focuskey" and certificate leaf = H"23997c9c3ce745ac73838dd2b6870b743785b492"`）。
  - 证书 `.p12`、高强度密码与 40 位大写 SHA-1 指纹仅加密托管于 GitHub 受保护 `release` 环境 Secrets（`APPLE_SIGNING_CERT_P12`、`APPLE_SIGNING_CERT_PASSWORD`、`APPLE_SIGNING_IDENTITY`）及维护者本机登录钥匙串备份（service `com.geekmai.focuskey.release-codesign`，条目 `p12-base64`、`p12-password`、`cert-sha1`，本机不信任该自签名证书，磁盘不保留明文）。
  - `build.sh` 仅对 `Developer ID Application*` 追加 `--options runtime --timestamp`，对自签名证书保持普通 `codesign --force --sign "$SIGN_ID"`；未信任的固定自签名通用包已实测通过 `codesign --verify --deep --strict`、跨版本 Designated Requirement 匹配与 `Sources/Updater.swift` 严格静态验签（`OSStatus = 0`）。
- **辅助功能（AX）权限与 Gatekeeper 边界**：
  - **过渡版本（`0.8.0` → `0.8.1`）**：由于签名从临时签名（`cdhash`）切换为固定自签名证书（`certificate leaf = H"..."`），老用户升级到 `0.8.1` 时需在「系统设置 → 隐私与安全性 → 辅助功能」中完成**最后一次**重新勾选。
  - **后续应用内自动更新（`0.8.1` 起）**：同证书签发的新版本保持完全相同的 Designated Requirement，经应用内更新器下载（不带 `com.apple.quarantine`）并校验 Ed25519 清单后原子替换，**保留辅助功能授权且不再触发 Gatekeeper**。
  - **首次浏览器手动下载**：由于固定自签名证书未经 Apple 公证，首次从浏览器手动下载 DMG 打开仍需核实来源与 SHA-256，并按 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445) 放行一次。
  - **未来接入付费 Developer ID（可选）**：若后续更换为 `Developer ID Application` 证书并接入公证（`notarytool` + `stapler`），仅需更新 `release` 环境的三项证书 Secret；`publish` 流水线会自动识别 `developer-id` 模式并验证 `anchor apple generic`。

## 3. GitHub 端配置与日常发布步骤

1. **检查或一次性配置受保护环境与 Secret**：
   - 只读检查：`bash Tools/setup-github-release.sh --check`
   - 一次性配置：`bash Tools/setup-github-release.sh --apply`（创建仅允许 `v*.*.*` 标签部署的 `release` 环境，并将登录钥匙串中的正式 Ed25519 私钥经内存管道加密写入 `FOCUSKEY_RELEASE_ED25519_PRIVATE_KEY`）。
   - 代码签名证书三项 Secret（`APPLE_SIGNING_CERT_P12`、`APPLE_SIGNING_CERT_PASSWORD`、`APPLE_SIGNING_IDENTITY`）同样仅存放在受保护的 `release` 环境中，绝不写入仓库级 Secret。
   - 可选加固：在 GitHub 仓库 `Settings → Environments → release` 中可进一步启用 Required reviewers 人工审批。
2. **发布新版本步骤**：
   1. 更新 `Info.plist` 中的 `CFBundleShortVersionString`（如 `0.8.1`）与递增 `CFBundleVersion`（如 `12`），同步更新 `README.md` 与 `docs/releases/vX.Y.Z.md`。
   2. 本地运行 `bash Tests/run_tests.sh` 与 `python3 Tools/verify-release-assets.py --self-test` 确认回归测试与隔离构建全部通过。
   3. 提交并通过 PR 合并到 `main`（PR 自动运行无密钥 `verify` 作业，覆盖自签名证书打包与干净环境验签演练）。
   4. 在合并后的 `main` 提交上创建并推送稳定标签：`git tag vX.Y.Z && git push origin vX.Y.Z`。
   5. 流水线自动完成测试、固定证书签名通用打包与 DR 核验、Ed25519 清单签发验签、草稿核验并公开 Release。
