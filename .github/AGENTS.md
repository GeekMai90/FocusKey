# .github/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> workflows/release.yml: GitHub Actions 最小权限自动发布与演练流水线（双 job 均运行于 macos-26-intel runner 并断言 macOS 26+ SDK 与 LSMinimumSystemVersion >= 26.0）。PR、workflow_dispatch 与稳定标签均先运行无密钥 verify（回归测试、verify-release-assets.py 模拟草稿自测、ad-hoc 通用打包干跑，以及一次性临时自签名证书通用打包、删除临时钥匙串后干净 Mac 验签/DR 核验与生产 Updater dry-run）；仅稳定 vX.Y.Z 标签通过 verify 后才进入受保护 release 环境，在打包签名步骤独占代码签名证书 Secrets（禁止回退临时签名、签名后立即恢复搜索列表并删除临时钥匙串、校验 certificate leaf DR），再先无密编译工具、独立最小步骤 stdin 传入 Ed25519 私钥签发通用清单、无密双架构验签，最后按唯一 Release ID 创建草稿、核验全部三附件 SHA-256、公开并做公开后 latest 核查。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
