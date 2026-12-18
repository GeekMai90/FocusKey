# FocusKey - 按应用配置热键，一键呼出 ChatGPT、豆包或微信、聚焦主聊天框、再次隐藏
Swift 5 语言模式 + AppKit + ServiceManagement + Carbon HotKey + macOS Accessibility，最低 macOS 14。
<directory>
Sources/ - 菜单栏图标、按需启动同一可执行文件的临时设置进程、登录项管理、快捷键、前台切换与输入框识别，详见 Sources/AGENTS.md
build/ - 本地生成的应用包，不提交
</directory>
<config>
Info.plist - 菜单栏应用身份、应用图标声明与系统版本
FocusKey.icns - 访达和系统设置使用的多尺寸彩色图标，构建时复制到 Resources，菜单栏仍由 FocusMark 单独绘制
build.sh - 编译并签名本机应用，SIGN_ID 可指定本机签名证书
README.md - 安装、授权与试用说明
FocusKey.png - GitHub 项目介绍使用的图标预览
LICENSE - MIT 开源许可证
</config>
只在用户按下注册的快捷键或选择应用行右键菜单的试用呼出时切换。禁止采集对话内容、合成输入或对目标应用以外的进程写入焦点。
