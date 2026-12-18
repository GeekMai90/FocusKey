# Sources/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> FocusKey.swift: AppEntry 一次性迁移旧应用、默认热键与聚焦偏好，空清单也持久化。菜单栏与 --settings-window 子进程交接热键，管道传递页面选择，子进程结束后重新加载清单。
> SettingsController.swift: 启动器与设置页共用六行列表确定的窗口尺寸，设置页按需懒加载，切页只改变内容可见性，超过六行后滚动。表头与行共用快捷键、聚焦和启用列中心，仅支持聚焦的应用显示聚焦开关。移除确认后取消任务并释放绑定。
> SystemOptions.swift: 设置页依次显示 SMAppService 登录项和 AX 授权状态。KeyboardOptions 保存四项偏好，按需通过分布式通知请求主进程刷新，仅异常时显示错误和重试入口。
> KeyboardEngine.swift: 菜单栏进程在授权后默认拦截三组诊断快捷键，独立于 Hyper、轻按 Esc、Meh 和 Vim 导航开关。按已启用功能动态订阅事件掩码，停用 Hyper 时立即清除按压状态，后台按请求顺序安装或撤回 HID 映射，仅最新请求回写状态，按键码配对释放，休眠或事件流中断后清空按压状态。
> CapsMapping.swift: 通过 hidutil 临时将 Caps Lock 映射至菜单键，避免覆盖已有全局映射，在停用或正常退出时仅撤销自身条目。
> FocusMark.swift: 用 AppKit 绘制四角和插入符，菜单栏自动适配背景。
> Shortcut.swift: 按 bundle ID 保存绑定和开关，共享单个 Carbon 热键回调，未设置时不占用热键，首次录制成功自动启用，停用保留绑定，移除或释放时注销热键。
> Switcher.swift: ChatApp 仅描述聚焦能力，所有应用统一激活与隐藏，匹配能力且启用聚焦才监听激活通知并调用 Composer。
> Composer.swift: 按应用区分输入框规则，排除内嵌网页，微信只匹配 chat_input_field，在专用后台队列批量读取辅助功能属性查找主输入框，验证焦点并返回诊断，不读取输入内容。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
