# Sources/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> FocusKey.swift: AppEntry 一次性迁移旧应用、默认热键与聚焦偏好，空清单也持久化。菜单栏与 --settings-window 子进程交接应用热键并核验父进程，支持 --system-options / --about / --section 直达对应分区与管道分区/更新指令，采用全尺寸内容透明标题栏与 unified 样式承载 SwiftUI 液态玻璃设置窗口；菜单栏进程持有按键映射、屏幕键显示及全局切换热键，右键通过临时挂载 statusItem.menu 原生弹出无图标精简菜单（设置/屏幕按键显示/检查更新/退出），关闭后卸载以保留左键直达快捷启动。
> SettingsShell.swift: 定义五分区 SettingsSection（通用、快捷启动、按键映射、按键显示、关于，含 System Settings 风格彩色连续圆角 SF Symbol 图标与侧边栏搜索关键词；按键映射保留“键盘增强/改键”搜索别名，通用不含更新关键词）、共享 Hyper/Meh 键帽录制控件 ShortcutCapsRepresentable、通用分组行标签、权限状态徽章，以及基于 #available(macOS 26.0, *) 的原生 .buttonStyle(.glass)/GlassEffectContainer 兼容封装。
> SettingsController.swift: 继承 NSHostingController 托管 SwiftUI NavigationSplitView，在 macOS 26 Tahoe 呈现加宽浮动内嵌式液态玻璃侧边栏（不含顶部应用身份块）与胶囊搜索栏；通过 macOS 26 原生 ToolbarSpacer(.flexible)（旧版用空 Spacer）保持统一 NSToolbar 常驻，避免无操作按钮分区卸载工具栏引起窗口圆角、侧边栏 inset 与标题栏塌陷，仅快捷启动显示「添加应用」按钮且无常驻刷新按钮；快捷启动页使用 Grouped Form 列表展示「应用/快捷键/聚焦输入框/启用」对齐表头、缓存图标、复用的 Hyper/Meh 键帽录制器、聚焦与启用开关及移除确认，按键显示页通过 onOpenGeneralSettings 回调跳转通用页管理权限，菜单栏更新检查直达「关于」页，协调五分区刷新与热键录制生命周期。
> AboutSettingsView.swift: 提供 FocusKey 自有原生 Grouped Form「关于」页面，展示居中应用图标、名称、版本/构建号、真实产品说明、复用 SystemOptionsStore 的软件更新入口以及真实 GitHub 项目/发行页/Issues/MIT 协议链接。
> ScreenKeyDisplay.swift: 以独立 listen-only event tap 按需读取 keyDown/keyUp/flagsChanged 及可选鼠标键；仅已设置全局切换快捷键、已启用、Input Monitoring 已授权且非安全输入时创建 tap 并按需启动带 tolerance 的监测定时器；服务层仅以 Set<Int> 键码集合追踪按压状态而不保留任何字符；停用、未授权、权限撤销、安全输入或休眠时立即停止 tap 并立即清空浮层与短暂状态（停用或休眠时同时停止监测定时器，不展示延迟关闭/未授权浮层提示）；订阅 kTISNotifySelectedKeyboardInputSourceChanged 缓存键盘布局与内存外观偏好，按实际 CGEventFlags 完整拼装 ⌃⌥⇧⌘ 与键帽数组交给浮层，不记录字符。
> ScreenKeyOverlay.swift: 以非激活浮动 NSPanel + 原生液态玻璃底板（macOS 26 NSGlassEffectView / 旧版 NSVisualEffectView）绘制紧致自适应尺寸、同心圆角的 Default（独立键帽胶囊）/Minimal（紧凑胶囊）/Svelte（精简双层）三种浮层样式，以及仅在明确开启且已授权时展示的「按键屏幕显示开启」提示胶囊；响应按键与可选鼠标点击，按锚点稳定调整尺寸，支持拖动、位置偏好、颜色/字号和停留淡出；淡出结束或 clear() 时立即释放全部 token、修饰符与提示字符串并隐藏面板，仅持久化用户拖动坐标。
> ScreenKeySettings.swift: 提供原生 SwiftUI Grouped Form 版本的 ScreenKeySettingsFormView 与 ScreenKeySettingsStore，直接读写 ScreenKeyPreferences（已清理旧版未使用的 AppKit 视图）；「通用」页是输入监控权限唯一管理入口，ScreenKeySettingsFormView 不发起权限请求，已授权时完全隐藏权限提示行，未授权/尚未决定时展示简明引导并通过 onOpenGeneralSettings 回调导航至通用页；顶部直接以单行 ShortcutCapsRepresentable 键帽录制器与清空按钮配置全局切换快捷键（支持点击清除或录制期按 Delete 清空；清空后自动关闭并禁用屏幕键显示，菜单栏项同步置灰；仅保存键码与修饰键，按 Esc 取消）；页面可见期间按带 tolerance 的 1 秒定时器轮询权限并订阅分布式通知保持同步。
> SystemOptions.swift: 提供 SystemOptionsStore 与原生 Grouped Form 的通用页（启动与系统权限，不含更新行，是辅助功能与输入监控权限唯一管理入口）和按键映射页，统一管理 SMAppService 登录项、GitHub 软件更新（由关于页展示，含原地替换/仅下载/官网手动策略与 helper 早退处理）、辅助功能状态、用户可控的输入监控状态及四项按键映射开关，不复制偏好状态。
> Updater.swift: 严格解析版本与官方链接并在重定向前拦截非法目标，单次重调度 24 小时低频静默检查并仅在有效检查后写入时间；默认内嵌 FocusKey 正式 Ed25519 公钥（兼容本机 Apple Development 签名，并支持 Developer ID 绑定；无有效清单或信任锚点时降级手动入口），纯 Ed25519 绑定清单代码摘要或已验镜像内容，未背书整镜像时仅交付已验 FocusKey.app；校验暂存包签名、Mach-O 切片/子类型/部署目标与分架构最低系统版本，仅用内核级 RENAME_SWAP、按实际条目数完整扫描进程并严禁在未确认退出/扫描失败/启动超时时并行重启旧版，helper 对未验证或已死调用者零副作用拒绝，仅清理已认证事务。
> KeyboardEngine.swift: 菜单栏进程在授权后默认拦截三组诊断快捷键，独立于 Hyper、轻按 Esc、Meh 和 Vim 导航开关。按已启用功能动态订阅事件掩码，停用 Hyper 时立即清除按压状态，后台按请求顺序安装或撤回 HID 映射，仅最新请求回写状态，按键码配对释放，休眠或事件流中断后清空按压状态。
> CapsMapping.swift: 通过 hidutil 临时将 Caps Lock 映射至菜单键，避免覆盖已有全局映射，在停用或正常退出时仅撤销自身条目。
> FocusMark.swift: 用 AppKit 绘制四角和插入符，菜单栏自动适配背景。
> Shortcut.swift: 按 bundle ID 保存绑定和开关，共享单个 Carbon 热键回调，未设置时不占用热键，首次录制成功自动启用，停用保留绑定，移除或释放时注销热键。
> Switcher.swift: ChatApp 仅描述聚焦能力，所有应用统一激活与隐藏，匹配能力且启用聚焦才监听激活通知并调用 Composer。
> Composer.swift: 按应用区分输入框规则，排除内嵌网页，微信只匹配 chat_input_field，在专用后台队列批量读取辅助功能属性查找主输入框，验证焦点并返回诊断，不读取输入内容。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
