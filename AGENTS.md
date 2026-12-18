# FocusKey - 用户自选应用的快捷启动器，ChatGPT、豆包和微信可单独开启输入框聚焦
Swift 5 语言模式 + AppKit + ServiceManagement + Carbon HotKey + Core Graphics 事件过滤 + hidutil + macOS Accessibility，最低 macOS 14。
<directory>
Sources/ - 菜单栏与可选键盘增强、按需启动的窗口进程、应用启动器、独立设置页、快捷键与输入框识别，详见 Sources/AGENTS.md
build/ - 本地生成的应用包与可选的 sign-id 签名身份，不提交
</directory>
<config>
Info.plist - 菜单栏应用身份、应用图标声明与系统版本
FocusKey.icns - 访达和系统设置使用的多尺寸彩色图标，构建时复制到 Resources，菜单栏仍由 FocusMark 单独绘制
build.sh - 编译并签名本机应用，依次使用 SIGN_ID、build/sign-id、临时签名
README.md - 安装、授权与试用说明
FocusKey.png - GitHub 项目介绍使用的图标预览
LICENSE - MIT 开源许可证
</config>
只在用户按下注册的快捷键或选择试用呼出时切换。禁止采集对话内容、记录键入文本或对目标应用以外的进程写入焦点。仅允许用户主动开启的键盘增强在对应实体按键触发时转换修饰键、方向键和 Esc，禁止其他合成输入。
