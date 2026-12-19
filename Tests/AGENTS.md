# Tests/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> ScreenKeyGestureTests.swift: 使用纯事件参数验证开关热键长按、松键顺序、后续键盘和鼠标输入。
> ShowDesktopTests.swift: 验证多应用隐藏、重复按键、按需重开、后台补隐藏（等待实际回调）、过期任务取消、主线程回退和退出处理。
> UpdaterTests.swift: 更新器全量生产路径回归测试，串行核对单次重调度间隔与次数，覆盖零副作用未认证/已死调用者拒绝、纯 Ed25519 暂存包内容与 appCDHash 绑定及交换前复核、Probe 全回滚场景（noExit/reverseFailure/timeout/unverifiedAlive/124/扫描失败/unsupported RENAME_SWAP）、完整 proc_listallpids 扫描、FAT64 防下溢与分架构最低版本、真实 302 重定向拦截、早退回调无竞态与防覆盖手动下载。
> run_tests.sh: 在临时目录中编译并运行隔离回归测试、原生与通用隔离构建，以及使用独立测试 Bundle ID 的真实 --update-helper CLI 零副作用拒绝边界实测，不触碰已安装应用、运行实例、用户偏好或用户下载目录。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
