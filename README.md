<p align="center"><img src="FocusKey.png" width="112" alt="FocusKey"></p>

# FocusKey

一款轻量的 macOS 菜单栏快捷启动器。按一下快捷键启动或呼出应用，再按即可隐藏。部分聊天应用还可以自动聚焦当前对话的输入框。

**[下载 FocusKey 0.7.0（DMG）](https://github.com/GeekMai90/FocusKey/releases/download/v0.7.0/FocusKey-0.7.0-universal.dmg)** · [全部版本](https://github.com/GeekMai90/FocusKey/releases)

适用于 macOS 14 及以上，支持 Apple 芯片和 Intel。打开 DMG，将 FocusKey 拖入 Applications 文件夹，再从「应用程序」启动。

此版本使用临时签名，未经 Apple 公证。首次打开可能被 macOS 拦截。请先核实下载来源，再参阅 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)。

## 自动聚焦输入框

新安装从空列表开始。添加 ChatGPT / Codex、豆包或微信后，可在「启用」左侧的「聚焦」列开启自动聚焦输入框。其他应用的这一列留空。微信需要先选中一个会话。旧版升级会保留原来的应用、快捷键及聚焦行为。

点击任意应用行的「…」或右键选择「从启动器移除…」，确认后清除该项绑定和聚焦偏好，Mac 上的应用仍会保留。

## 从源码安装

需要 macOS 14 或更高版本，以及 Xcode 命令行工具。项目使用 Swift 和 AppKit，无第三方依赖。

```bash
git clone https://github.com/GeekMai90/FocusKey.git
cd FocusKey
bash build.sh
open build
```

将生成的 `FocusKey.app` 拖到「应用程序」文件夹后打开。更新时请先退出旧版。建议持续使用同一开发证书，在本地 `build/sign-id` 中保存一行签名身份的 SHA-1 指纹，也可用环境变量 `SIGN_ID` 覆盖。两者均未指定时使用临时签名，重新构建后可能需要再次授权。

## 使用方法

1. 左键点击菜单栏图标打开启动器，点击「添加应用」选择应用。首次录制快捷键成功后自动启用。仅呼出或隐藏应用无需辅助功能权限。
2. 点击齿轮或按 ⌘, 进入设置，也可从菜单栏右键选择「FocusKey 设置…」。如需自动聚焦，点击「请求权限」，在「系统设置 → 隐私与安全性 → 辅助功能」中允许 FocusKey，返回后确认显示「已授权」。点「返回」或按 Esc 回到启动器。
3. 点击应用旁的快捷键录制新组合。使用字母或数字搭配 Control、Option、Command 中的至少一个，避免与其他工具冲突。关闭开关会释放快捷键并保留原组合。
4. 切到其他应用，按快捷键试用。也可以右键点击应用行试用呼出。需要登录时自动运行，可开启「开机启动」。

## 键盘增强

FocusKey 运行且已获辅助功能授权时，默认拦截 ⌃⌥⇧⌘ 搭配逗号、句号或斜杠的三组系统诊断快捷键。即使关闭下方四项改键，这项保护仍然生效。

以下四项默认关闭，可在齿轮设置中按需开启。若已使用 Karabiner，请先停用对应规则。键帽上的 Hyper 表示 ⌃⌥⇧⌘，Meh 表示 ⌃⌥⇧，悬停可查看原始组合。

| 选项 | 操作 |
| --- | --- |
| Caps Lock 作为 Hyper | 按住 Caps Lock 再按其他键 |
| 轻按 Caps Lock 发送 Esc | 开启 Hyper 后，单独按下并在一秒内松开 |
| 右 Option 作为 Meh | 按住右 Option 再按其他键 |
| Vim 方向键 | Hyper + H/J/K/L 对应左、下、上、右，Hyper + 分号对应 ⌘→ |

导航和屏蔽也适用于直接按下四个修饰键的情况。这些组合优先于应用热键。所有键盘共用规则，不配置 F 键。Caps Lock 增强使用系统菜单键中转，实体菜单键也会触发 Hyper。已有其他全局 UserKeyMapping 时不会覆盖。关闭 Hyper 或正常退出时会撤回映射，强制结束后可重新打开 FocusKey 并关闭 Hyper 恢复。

## 权限与运行方式

没有辅助功能权限时仍可呼出和隐藏应用。FocusKey 通过 macOS 辅助功能接口识别输入框，不读取输入框的文本值，不模拟打字，也不上传聊天内容。应用界面更新、窗口切换或多个候选框难以区分时，自动聚焦可能跳过。

后台由菜单栏进程响应快捷键，不轮询输入框。设置窗口打开时由临时进程接管快捷键。关闭窗口后临时进程退出，菜单栏进程重新读取配置并接管快捷键。最小化会保留设置进程。

## 许可证

[MIT](LICENSE)
