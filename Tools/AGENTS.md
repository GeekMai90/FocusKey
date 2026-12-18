# Tools/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> ReleaseManifestTool.swift: 从登录钥匙串或 stdin/受控文件读取 FocusKey 正式 Ed25519 私钥（绝不输出），校验与内嵌公钥一致后为指定 DMG 生成签名清单（单架构写入 appCDHash，多架构通用包签名前置 appCDHash=nil 以兼容双架构与本机 0.7.0），支持全架构生产验签与临时测试密钥无密 dry-run 演练。
> sign-release-manifest.sh: 支持无密预编译（build）及调用 ReleaseManifestTool，供 CI 最小密钥步骤隔离执行。
> package-release.sh: 本地与 CI 共用的通用构建打包脚本，校检 Info.plist 版本、通用架构（arm64 + x86_64）与严格签名，产出兼容更新器的 DMG 与 .sha256。
> verify-release-assets.py: 独立 GitHub Release 附件校验脚本，从 JSON 文件读取元数据并校验全部三附件的状态、大小与 SHA-256（缺 digest 自动回读，绝不跳过），内置 --self-test 供 CI 无密演练覆盖。
> setup-github-release.sh: 一次性 GitHub 受保护 release 环境（限定 v*.*.* 标签）与 Ed25519 Secret 预检/内存管道上传脚本，对 API/权限异常硬失败，绝不先改环境或删已有策略。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
