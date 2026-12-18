# .github/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> workflows/release.yml: GitHub Actions 最小权限自动发布与演练流水线。PR、workflow_dispatch 与稳定标签均先运行无密钥 verify（回归测试、verify-release-assets.py 模拟草稿自测、通用打包与临时测试密钥 dry-run）；仅稳定 vX.Y.Z 标签通过 verify 后才进入受保护 release 环境，先无密编译工具、独立最小步骤 stdin 传入 Ed25519 私钥签发通用清单、无密双架构验签，再按唯一 Release ID 创建草稿、核验全部三附件 SHA-256、公开并做公开后 latest 核查。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
