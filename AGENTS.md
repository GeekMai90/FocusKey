# FocusKey - 用户自选应用的快捷启动器，ChatGPT、豆包和微信可单独开启输入框聚焦
Swift 5 语言模式 + SwiftUI/AppKit 原生设置窗口与浮层 + ServiceManagement + Carbon HotKey/键盘布局 + Core Graphics 事件过滤 + IOKit Input Monitoring + hidutil + macOS Accessibility + CryptoKit + Security，最低 macOS 26（Tahoe 原生 Liquid Glass 侧边栏、浮动工具栏与浮层）。
<directory>
.github/ - GitHub Actions 最小权限验证、无密演练与稳定标签自动发布流水线，详见 .github/AGENTS.md
Sources/ - 菜单栏与可选按键映射（含显示桌面）、用户授权并成功监听后按需创建的屏幕按键浮层及独立开关提示、GitHub 更新检查与安全自更新、按需启动的现代侧边栏五分区设置窗口（通用/快捷启动/按键映射/按键显示/关于）、快捷键与输入框识别，详见 Sources/AGENTS.md
Tools/ - 通用发布打包、Ed25519 清单签名/验签/干跑工具与一次性 GitHub 受保护环境配置脚本，不参与主应用编译，详见 Tools/AGENTS.md
Tests/ - 隔离运行的按键显示、显示桌面与更新器回归测试套件与执行脚本，不触碰已安装应用、运行实例与用户下载目录，详见 Tests/AGENTS.md
docs/ - 中文自动发布、签名策略说明与版本发布说明，详见 docs/AGENTS.md
build/ - 本地生成的应用包、安装包与可选的 sign-id 签名身份，不提交
</directory>
<config>
Info.plist - 菜单栏应用身份、图标、最低系统版本与按键显示的 Input Monitoring 用途说明
FocusKey.icns - 访达和系统设置使用的多尺寸彩色图标，构建时复制到 Resources，菜单栏仍由 FocusMark 单独绘制
build.sh - 编译并签名本机或通用应用（可选 UNIVERSAL=1），依次使用 SIGN_ID、build/sign-id、临时签名
README.md - 安装、授权与试用说明
FocusKey.png - GitHub 项目介绍使用的图标预览
LICENSE - MIT 开源许可证
</config>
只在用户按下注册的快捷键或选择试用呼出时切换。用户开启显示桌面后，Hyper + 单引号可隐藏当前桌面普通窗口所属应用、复查并补隐藏遗漏项，不主动恢复或激活应用。禁止分析对话内容或对目标应用以外的进程写入焦点。按键映射仅在用户主动开启且对应实体按键触发时转换修饰键、方向键和 Esc，禁止其他合成输入。按键字符读取仅有一个例外：用户主动开启屏幕键显示并授予 Input Monitoring 权限期间，允许将全局按键及其当前布局字符短暂呈现在屏幕浮层；事件和字符只保留在进程内存供浮层绘制，停留与淡出结束后立即清除，绝不写入偏好、日志、崩溃诊断、文件或同步服务。功能关闭、权限丢失或 macOS 安全输入期间必须停止监听并清除浮层内容。
