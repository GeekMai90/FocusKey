# Tools/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> ReleaseManifestTool.swift: 从登录钥匙串或 stdin/受控文件读取 FocusKey 正式 Ed25519 私钥（绝不输出），校验与内嵌公钥一致后为指定 DMG 生成包含版本、摘要、架构、最低系统版本与 appCDHash 的签名清单，支持生产验签与临时测试密钥无密 dry-run 演练。
> sign-release-manifest.sh: 临时编译并调用 ReleaseManifestTool，不污染主应用构建产物。
> package-release.sh: 本地与 CI 共用的通用构建打包脚本，校检 Info.plist 版本、通用架构（arm64 + x86_64）与严格签名，产出兼容更新器的 DMG 与 .sha256。
> setup-github-release.sh: 一次性 GitHub 受保护 release 环境（限定 v*.*.* 标签）与 Ed25519 Secret 配置检查/安全内存管道上传脚本，默认只读 --check，不覆盖未知已有密钥。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
