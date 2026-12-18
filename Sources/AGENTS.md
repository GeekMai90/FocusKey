# Sources/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> FocusKey.swift: AppEntry 一次性迁移旧应用、默认热键与聚焦偏好，空清单也持久化。菜单栏与 --settings-window 子进程交接应用热键并核验父进程，支持 --system-options 直达通用分区与管道分区/更新指令，采用全尺寸内容透明标题栏与 unified NSToolbar 承载 macOS 26 液态玻璃侧边栏设置窗口；菜单栏进程持有键盘增强、屏幕键显示及全局切换热键，状态菜单显示按键显示开关和授权等待状态。
> SettingsShell.swift: 定义四分区 SettingsSection（通用、快捷启动、键盘增强、按键显示）、统一布局常量、浅深色自适应背景与卡片描边、透明背景的 sourceList NSTableView 侧边栏控制器（在 macOS 26 由 NSSplitViewItem 自动呈现浮动液态玻璃，macOS 14/15 自动回退原生半透明侧边栏），以及适配浮动侧边栏安全区的右侧标题栏与 overlay 滚动页面外壳。
> SettingsController.swift: 基于 NSSplitViewController 与 NSSplitViewItem(sidebarWithViewController:) 协调四分区导航、懒加载、刷新和移除生命周期，切页时停止热键录制并按需挂载/卸载页面以精确控制按键显示权限轮询。快捷启动页保留水平栈居中的「添加应用」按钮、六行可视区滚动列表、表头与行共享列中心、聚焦开关及移除确认；通用/键盘增强/按键显示页直接复用 SystemOptions、KeyboardOptions 与 ScreenKeySettingsView，不复制偏好状态。
> ScreenKeyDisplay.swift: 以独立 listen-only event tap 按需读取 keyDown/keyUp/flagsChanged 及可选鼠标键；仅启用且 Input Monitoring 已授权时创建 tap，安全输入、权限撤销或停用时销毁 tap 并清除短暂状态。按当前键盘布局生成标签，经内存接口交给浮层，不记录字符。
> ScreenKeyOverlay.swift: 以非激活浮动 NSPanel 绘制 Default、Minimal、Svelte 三种样式，响应按键与可选鼠标点击，支持拖动、位置偏好、颜色/字号和停留淡出；淡出结束清空文本，只持久化窗口坐标。
> ScreenKeySettings.swift: 提供独立自适应浅深色的 ScreenKeySettingsView 内容组件，不管理 SettingsController、主窗口或导航。开关、Input Monitoring 指引、模式、可视化样式、颜色、字号、停留/淡出和全局切换快捷键由原生控件写入偏好，并订阅分布式通知保持与菜单栏同步；快捷键通过组合选择器只保存键码/修饰键，不另设本地按键监听；父级按 preferredHeight 放置并可调用 refresh。
> SystemOptions.swift: 通用页按「启动与更新」「系统权限」「权限与隐私说明」分组展示 SMAppService 登录项、GitHub 软件更新行（发现新版显示「查看更新」，弹窗按原地/仅下载/官网手动区分操作，检查浏览器打开结果并处理 helper 早退与已验应用交付）、辅助功能状态与用户可控的输入监控状态/指引。KeyboardOptions 保存四项偏好，按需通过分布式通知请求主进程刷新，仅异常时显示错误和重试入口。
> Updater.swift: 严格解析版本与官方链接并在重定向前拦截非法目标，单次重调度 24 小时低频静默检查并仅在有效检查后写入时间；默认内嵌 FocusKey 正式 Ed25519 公钥（兼容本机 Apple Development 签名，并支持 Developer ID 绑定；无有效清单或信任锚点时降级手动入口），纯 Ed25519 绑定清单代码摘要或已验镜像内容，未背书整镜像时仅交付已验 FocusKey.app；校验暂存包签名、Mach-O 切片/子类型/部署目标与分架构最低系统版本，仅用内核级 RENAME_SWAP、按实际条目数完整扫描进程并严禁在未确认退出/扫描失败/启动超时时并行重启旧版，helper 对未验证或已死调用者零副作用拒绝，仅清理已认证事务。
> KeyboardEngine.swift: 菜单栏进程在授权后默认拦截三组诊断快捷键，独立于 Hyper、轻按 Esc、Meh 和 Vim 导航开关。按已启用功能动态订阅事件掩码，停用 Hyper 时立即清除按压状态，后台按请求顺序安装或撤回 HID 映射，仅最新请求回写状态，按键码配对释放，休眠或事件流中断后清空按压状态。
> CapsMapping.swift: 通过 hidutil 临时将 Caps Lock 映射至菜单键，避免覆盖已有全局映射，在停用或正常退出时仅撤销自身条目。
> FocusMark.swift: 用 AppKit 绘制四角和插入符，菜单栏自动适配背景。
> Shortcut.swift: 按 bundle ID 保存绑定和开关，共享单个 Carbon 热键回调，未设置时不占用热键，首次录制成功自动启用，停用保留绑定，移除或释放时注销热键。
> Switcher.swift: ChatApp 仅描述聚焦能力，所有应用统一激活与隐藏，匹配能力且启用聚焦才监听激活通知并调用 Composer。
> Composer.swift: 按应用区分输入框规则，排除内嵌网页，微信只匹配 chat_input_field，在专用后台队列批量读取辅助功能属性查找主输入框，验证焦点并返回诊断，不读取输入内容。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
