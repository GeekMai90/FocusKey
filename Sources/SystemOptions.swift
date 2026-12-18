/**
 * [INPUT]: 辅助功能信任状态、用户请求记录和 SMAppService 登录项
 * [OUTPUT]: 权限状态与开机启动开关
 * [POS]: 本地只记录请求历史，授权与登录项以系统回读为准
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import ServiceManagement

final class SystemOptions: SettingsSurface {
    private let privacy = NSButton()
    private let login = NSSwitch()
    private let approval = NSButton()
    private var status: NSTextField!
    private let requestKey = "requestedAccessibility"

    func configure() {
        styleCard()
        for (name, symbol, y) in [("辅助功能","accessibility",23),("开机启动","power",69)] {
            let image = NSImageView(frame:NSRect(x:22,y:y-9,width:18,height:18))
            image.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
            image.contentTintColor = .secondaryLabelColor
            addSubview(image)
            _ = text(name, NSRect(x:52,y:y-9,width:110,height:20))
        }
        divider(46, inset:52)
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
        approval.frame = NSRect(x:205,y:55,width:140,height:28)
        login.controlSize = .small
        login.sizeToFit()
        login.setFrameOrigin(NSPoint(x:375-login.frame.width/2,y:69-login.frame.height/2))
        login.setAccessibilityLabel("开机启动")
        login.toolTip = "登录 Mac 后自动在菜单栏运行 FocusKey"
        login.target = self
        login.action = #selector(changeLogin)
        addSubview(login)
        refresh()
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        let requested = UserDefaults.standard.bool(forKey:requestKey)
        privacy.isHidden = trusted
        privacy.title = requested ? "打开系统设置" : "请求权限"
        privacy.frame = NSRect(x:296,y:9,width:106,height:28)
        status.frame = NSRect(x:166,y:14,width:trusted ? 226 : 126,height:19)
        status.textColor = trusted ? .systemGreen : .secondaryLabelColor
        status.stringValue = trusted ? "已授权" : (requested ? "已请求，待授权" : "")
        let state = SMAppService.mainApp.status
        login.state = state == .enabled ? .on : .off
        approval.isHidden = state != .requiresApproval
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
