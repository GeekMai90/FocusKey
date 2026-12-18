<p align="center"><img src="FocusKey.png" width="112" alt="FocusKey"></p>

# FocusKey

一款轻量的 macOS 菜单栏工具。按一下快捷键，呼出聊天应用并聚焦当前对话的输入框。应用在前台时，再按同一快捷键即可隐藏。

**[下载 FocusKey 0.6.0（DMG）](https://github.com/GeekMai90/FocusKey/releases/download/v0.6.0/FocusKey-0.6.0-universal.dmg)** · [全部版本](https://github.com/GeekMai90/FocusKey/releases)

适用于 macOS 14 及以上，支持 Apple 芯片和 Intel。打开 DMG，将 FocusKey 拖入 Applications 文件夹，再从「应用程序」启动。

此版本使用临时签名，未经 Apple 公证。首次打开可能被 macOS 拦截。请先核实下载来源，再参阅 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)。

## 支持的应用

| 应用 | 默认快捷键 | 应用标识 |
| --- | --- | --- |
| ChatGPT / Codex | ⌃⌥⌘J | `com.openai.codex` |
| 豆包 | ⌃⌥⌘G | `com.bot.pc.doubao` |
| 微信 | ⌃⌥⌘W | `com.tencent.xinWeChat` |

每个应用都能单独设置快捷键和启用状态。微信需要先选中一个会话，才能聚焦聊天输入框。

## 从源码安装

需要 macOS 14 或更高版本，以及 Xcode 命令行工具。项目使用 Swift 和 AppKit，无第三方依赖。

```bash
git clone https://github.com/GeekMai90/FocusKey.git
cd FocusKey
bash build.sh
open build
```

将生成的 `FocusKey.app` 拖到「应用程序」文件夹后打开。更新时请先退出旧版。脚本默认使用临时签名，重新构建后可能需要再次授权。如果有稳定的本机签名身份，可通过环境变量 `SIGN_ID` 指定。

## 使用方法

1. 左键点击菜单栏的聚焦光标打开设置。右键菜单可以退出应用。
2. 在「辅助功能」一行点击「请求权限」，状态会变为「已请求，待授权」。在「系统设置 → 隐私与安全性 → 辅助功能」中允许 FocusKey，返回后确认显示「已授权」。
3. 点击应用旁的快捷键录制新组合。使用字母或数字搭配 Control、Option、Command 中的至少一个，避免与其他工具冲突。关闭开关会释放快捷键并保留原组合。
4. 切到其他应用，按快捷键试用。也可以右键点击应用行试用呼出。需要登录时自动运行，可开启「开机启动」。

## 权限与运行方式

没有辅助功能权限时仍可呼出和隐藏应用。FocusKey 通过 macOS 辅助功能接口识别输入框，不读取输入框的文本值，不模拟打字，也不上传聊天内容。应用界面更新、窗口切换或多个候选框难以区分时，自动聚焦可能跳过。

后台由菜单栏进程响应快捷键，不轮询输入框。设置窗口打开时由临时进程接管快捷键。关闭窗口后临时进程退出，菜单栏进程重新读取配置并接管快捷键。最小化会保留设置进程。

## 许可证

[MIT](LICENSE)
