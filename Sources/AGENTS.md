# Sources/
> L2 | 父级: [../AGENTS.md](../AGENTS.md)
> 成员清单
> FocusKey.swift: AppEntry 一次性迁移旧应用、默认热键与聚焦偏好，空清单也持久化。菜单栏与 --settings-window 子进程交接应用热键并核验父进程，菜单栏进程持有键盘增强、屏幕键显示及全局切换热键；状态菜单显示按键显示开关和授权等待状态。
> SettingsController.swift: 启动器与设置页共用六行列表确定的窗口尺寸，设置页按需懒加载并传递父进程核验上下文，切页只改变内容可见性，超过六行后滚动。添加按钮内的图文通过水平栈居中，按钮负责点击与无障碍语义。表头与行共用快捷键、聚焦和启用列中心，仅支持聚焦的应用显示聚焦开关。移除确认后取消任务并释放绑定。
> ScreenKeyDisplay.swift: 以独立 listen-only event tap 按需读取 keyDown/keyUp/flagsChanged 及可选鼠标键；仅启用且 Input Monitoring 已授权时创建 tap，安全输入、权限撤销或停用时销毁 tap 并清除短暂状态。按当前键盘布局生成标签，经内存接口交给浮层，不记录字符。
> ScreenKeyOverlay.swift: 以非激活浮动 NSPanel 绘制 Default、Minimal、Svelte 三种样式，响应按键与可选鼠标点击，支持拖动、位置偏好、颜色/字号和停留淡出；淡出结束清空文本，只持久化窗口坐标。
> ScreenKeySettings.swift: 提供独立 ScreenKeySettingsView 内容组件，不管理 SettingsController、主窗口或导航。开关、Input Monitoring 指引、模式、可视化样式、颜色、字号、停留/淡出和全局切换快捷键由原生控件写入偏好；快捷键通过组合选择器只保存键码/修饰键，不另设本地按键监听；父级按 preferredHeight 放置并可调用 refresh。
> SystemOptions.swift: 设置页依次显示 SMAppService 登录项、AX 授权状态与 GitHub 软件更新行（发现新版显示「查看更新」，弹窗按原地/仅下载/官网手动区分操作，检查浏览器打开结果并处理 helper 早退与已验应用交付）。KeyboardOptions 保存四项偏好，按需通过分布式通知请求主进程刷新，仅异常时显示错误和重试入口。
> Updater.swift: 严格解析版本与官方链接并在重定向前拦截非法目标，单次重调度 24 小时低频静默检查并仅在有效检查后写入时间；默认内嵌 FocusKey 正式 Ed25519 公钥（兼容本机 Apple Development 签名，并支持 Developer ID 绑定；无有效清单或信任锚点时降级手动入口），纯 Ed25519 绑定清单代码摘要或已验镜像内容，未背书整镜像时仅交付已验 FocusKey.app；校验暂存包签名、Mach-O 切片/子类型/部署目标与分架构最低系统版本，仅用内核级 RENAME_SWAP、按实际条目数完整扫描进程并严禁在未确认退出/扫描失败/启动超时时并行重启旧版，helper 对未验证或已死调用者零副作用拒绝，仅清理已认证事务。
> KeyboardEngine.swift: 菜单栏进程在授权后默认拦截三组诊断快捷键，独立于 Hyper、轻按 Esc、Meh 和 Vim 导航开关。按已启用功能动态订阅事件掩码，停用 Hyper 时立即清除按压状态，后台按请求顺序安装或撤回 HID 映射，仅最新请求回写状态，按键码配对释放，休眠或事件流中断后清空按压状态。
> CapsMapping.swift: 通过 hidutil 临时将 Caps Lock 映射至菜单键，避免覆盖已有全局映射，在停用或正常退出时仅撤销自身条目。
> FocusMark.swift: 用 AppKit 绘制四角和插入符，菜单栏自动适配背景。
> Shortcut.swift: 按 bundle ID 保存绑定和开关，共享单个 Carbon 热键回调，未设置时不占用热键，首次录制成功自动启用，停用保留绑定，移除或释放时注销热键。
> Switcher.swift: ChatApp 仅描述聚焦能力，所有应用统一激活与隐藏，匹配能力且启用聚焦才监听激活通知并调用 Composer。
> Composer.swift: 按应用区分输入框规则，排除内嵌网页，微信只匹配 chat_input_field，在专用后台队列批量读取辅助功能属性查找主输入框，验证焦点并返回诊断，不读取输入内容。
> [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
