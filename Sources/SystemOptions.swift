/**
 * [INPUT]: 辅助功能信任状态、SMAppService 登录项、键盘偏好与菜单栏进程反馈
 * [OUTPUT]: 开机启动、辅助功能与四项键盘增强开关，键盘异常时显示错误和刷新入口
 * [POS]: 系统控件随共享窗口宽度靠右排列，进入页面和窗口重新激活时回读授权与登录项
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import ServiceManagement

final class KeyboardOptions: TopDownView {
    private let status = NSTextField(labelWithString: "")
    private lazy var retry = NSButton(title: "刷新", target: self, action: #selector(retryRefresh))
    private var switches = [KeyFeature: NSSwitch]()
    private var initialized = false
    private var hasError = false

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func configure() {
        let title = NSTextField(labelWithString: "键盘增强")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.frame = NSRect(x: 1, y: 0, width: 100, height: 22)
        addSubview(title)
        let entries: [(KeyFeature, String, String)] = [
            (.hyper, "Caps Lock 作为 Hyper", "按住配合其他键发送 ⌃⌥⇧⌘，同时占用实体菜单键"),
            (.escape, "轻按 Caps Lock 发送 Esc", "单独按下并在 1 秒内松开"),
            (.meh, "右 Option 作为 Meh", "按住配合其他键发送 ⌃⌥⇧"),
            (.navigation, "Vim 方向键", "Hyper + H J K L 对应 ← ↓ ↑ →，Hyper + 分号对应 ⌘→")
        ]
        let rowHeight: CGFloat = 52
        let card = SettingsSurface(frame: NSRect(x: 0, y: 30, width: bounds.width, height: CGFloat(entries.count) * rowHeight))
        for (index, entry) in entries.enumerated() {
            let y = CGFloat(index) * rowHeight
            if index > 0 { card.divider(y, inset: 16) }
            _ = card.text(entry.1, NSRect(x: 16, y: y+6, width: 390, height: 20))
            _ = card.text(entry.2, NSRect(x: 16, y: y+27, width: 410, height: 18), size: 11, secondary: true)
            let control = NSSwitch()
            control.controlSize = .small
            control.sizeToFit()
            control.setFrameOrigin(NSPoint(x: bounds.width-39-control.frame.width/2, y: y+26-control.frame.height/2))
            control.setAccessibilityLabel(entry.1)
            control.target = self
            control.action = #selector(change(_:))
            switches[entry.0] = control
            card.addSubview(control)
        }
        card.styleCard()
        addSubview(card)
        status.frame = NSRect(x: 2, y: card.frame.maxY + 11, width: bounds.width-64, height: 20)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        addSubview(status)
        retry.isHidden = true
        retry.controlSize = .small
        retry.frame = NSRect(x: bounds.width-60, y: card.frame.maxY + 6, width: 60, height: 26)
        addSubview(retry)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(receive(_:)),
            name: KeyFeature.status, object: nil)
    }

    @objc private func receive(_ note: Notification) {
        let message = note.object as? String ?? ""
        initialized = true
        hasError = !message.isEmpty
        status.stringValue = message
        retry.isHidden = message.isEmpty
    }

    @objc private func change(_ sender: NSSwitch) {
        guard let feature = switches.first(where: { $0.value === sender })?.key else { return }
        UserDefaults.standard.set(sender.state == .on, forKey: "keyboard." + feature.rawValue)
        refresh(notify: true)
    }

    @objc private func retryRefresh() {
        refresh(notify: true)
    }

    func refresh(notify: Bool = false) {
        for (feature, control) in switches {
            control.isEnabled = feature != .escape || KeyFeature.hyper.enabled
            control.state = control.isEnabled && feature.enabled ? .on : .off
        }
        if notify || !initialized || hasError {
            DistributedNotificationCenter.default().postNotificationName(KeyFeature.changed, object: nil,
                userInfo: nil, deliverImmediately: true)
        }
    }
}

final class SystemOptions: SettingsSurface {
    private let privacy = NSButton()
    private let login = NSSwitch()
    private let approval = NSButton()
    private var status: NSTextField!
    private var lastTrusted: Bool?
    private let requestKey = "requestedAccessibility"
    private let loginY: CGFloat = 23
    private let privacyY: CGFloat = 69

    func configure() {
        for (name, symbol, y) in [("开机启动","power",loginY),("辅助功能","accessibility",privacyY)] {
            let image = NSImageView(frame:NSRect(x:25,y:y-9,width:18,height:18))
            image.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
            image.contentTintColor = .secondaryLabelColor
            addSubview(image)
            _ = text(name, NSRect(x:62,y:y-9,width:100,height:20))
        }
        divider(46, inset:62)
        status = text("", .zero, size:12, secondary:true)
        status.alignment = .right
        for button in [privacy, approval] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            addSubview(button)
        }
        privacy.action = #selector(request)
        approval.title = "前往系统设置允许"
        approval.action = #selector(openLogin)
        approval.frame = NSRect(x:bounds.width - 209,y:loginY-14,width:140,height:28)
        login.controlSize = .small
        login.sizeToFit()
        login.setFrameOrigin(NSPoint(x:bounds.width - 39 - login.frame.width/2,y:loginY-login.frame.height/2))
        login.setAccessibilityLabel("开机启动")
        login.toolTip = "登录 Mac 后自动在菜单栏运行 FocusKey"
        login.target = self
        login.action = #selector(changeLogin)
        addSubview(login)
        styleCard()
    }

    @discardableResult
    func refresh() -> Bool {
        let trusted = AXIsProcessTrusted()
        let changed = lastTrusted != nil && lastTrusted != trusted
        lastTrusted = trusted
        let requested = UserDefaults.standard.bool(forKey:requestKey)
        privacy.isHidden = trusted
        privacy.title = requested ? "打开系统设置" : "请求权限"
        privacy.frame = NSRect(x:bounds.width - 118,y:privacyY-14,width:102,height:28)
        status.frame = NSRect(x:166,y:privacyY-9,width:bounds.width - (trusted ? 188 : 288),height:19)
        status.textColor = trusted ? .systemGreen : .secondaryLabelColor
        status.stringValue = trusted ? "已授权" : "未授权"
        let state = SMAppService.mainApp.status
        login.state = state == .enabled ? .on : .off
        approval.isHidden = state != .requiresApproval
        return changed
    }

    @objc private func request() {
        if !UserDefaults.standard.bool(forKey:requestKey) {
            UserDefaults.standard.set(true,forKey:requestKey)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
        } else if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refresh()
    }

    @objc private func openLogin() { SMAppService.openSystemSettingsLoginItems() }

    @objc private func changeLogin() {
        defer { refresh() }
        let service = SMAppService.mainApp
        do {
            if login.state == .on {
                if service.status == .requiresApproval { openLogin() }
                else if service.status != .enabled { try service.register() }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            let alert = NSAlert(error:error)
            alert.messageText = "无法更改开机启动设置"
            if let window { alert.beginSheetModal(for:window) }
        }
    }
}
