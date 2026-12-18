# .github/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> workflows/release.yml: GitHub Actions 最小权限自动发布与演练流水线。PR 与 workflow_dispatch 仅运行无密钥隔离测试、通用打包和临时测试密钥干跑；仅稳定 vX.Y.Z 标签推送且通过 verify 后才进入受保护 release 环境，用内存管道读取 Ed25519 私钥签发清单、草稿核验完整附件后公开 Release。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
