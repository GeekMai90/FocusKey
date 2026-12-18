# Sources/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> FocusKey.swift: 菜单栏进程打开设置前释放热键，由 --settings-window 子进程接管。管道传递重复打开请求，断开时子进程退出。子进程结束或启动失败后主进程重新读取配置并注册热键。
> SettingsController.swift: 按应用装配控件和图标，绘制键帽并按事件更新对应行，窗口关闭时一并释放。
> SystemOptions.swift: 展示辅助功能请求与授权状态，使用 SMAppService.mainApp 管理登录启动，回到前台时重新读取系统状态。
> FocusMark.swift: 用 AppKit 绘制四角和插入符，菜单栏自动适配背景。
> Shortcut.swift: 按应用保存绑定和开关，启动时只读配置，录制时拦截跨行冲突，停用释放 Carbon 热键，设置窗口内录制新组合，注册成功才替换已有绑定。
> Switcher.swift: ChatApp 集中定义 ChatGPT、豆包和微信标识与名称，管理激活、隐藏和停用或切换时取消聚焦请求。
> Composer.swift: 按应用区分输入框规则，排除内嵌网页，微信只匹配 chat_input_field，在后台通过辅助功能查找主输入框，验证焦点并返回诊断，不读取输入内容。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
