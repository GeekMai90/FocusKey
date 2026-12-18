/**
 * [INPUT]: AppEntry 的热键、目标应用图标与 SystemOptions
 * [OUTPUT]: 设置窗口的三列应用表、冲突提示与系统选项
 * [POS]: 仅窗口打开时装配 AppKit 控件，按热键事件更新对应行
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

class SettingsSurface: NSView {
    override var isFlipped: Bool { true }

    func text(_ string: String, _ frame: NSRect, size: CGFloat = 13, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        field.frame = frame
        field.font = .systemFont(ofSize: size, weight: .medium)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        addSubview(field)
        return field
    }

    func divider(_ y: CGFloat, inset: CGFloat) {
        let line = NSBox(frame: NSRect(x: inset, y: y, width: bounds.width - inset - 16, height: 1))
        line.boxType = .separator
        addSubview(line)
    }

    func styleCard() {
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.borderWidth = 0.5
        updateLayer()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

final class SettingsController: NSViewController {
    private let apps: [AppEntry]
    private var options: SystemOptions!
    init(apps: [AppEntry]) {
        self.apps = apps
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let height = CGFloat(36 + apps.count * 60)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 446, height: height + 128))
        let list = SettingsSurface(frame: NSRect(x: 16, y: 120, width: 414, height: height))
        list.styleCard()
        for (title, x, width) in [("应用",16,50),("快捷键",204,132),("启用",352,46)] {
            let field = list.text(title, NSRect(x:x,y:10,width:width,height:18), size:12, secondary:true)
            if x != 16 { field.alignment = .center }
        }
        for (index, app) in apps.enumerated() {
            let y = CGFloat(36 + 60 * index)
            list.divider(y, inset:index == 0 ? 16 : 62)
            let row = ApplicationRow(app:app, y:y)
            row.beforeRecord = { [weak self] in
                self?.apps.filter { $0.id != app.id }.forEach { $0.shortcut.stop() }
            }
            list.addSubview(row)
        }
        root.addSubview(list)
        options = SystemOptions(frame: NSRect(x: 16, y: 16, width: 414, height: 92))
        options.configure()
        root.addSubview(options)
        view = root
        preferredContentSize = root.frame.size
    }

    func refresh() { options?.refresh() }
}

private final class ApplicationRow: NSView {
    override var isFlipped: Bool { true }
    let app: AppEntry
    var beforeRecord: (() -> Void)?
    private let caps = ShortcutCaps(frame: NSRect(x:204,y:13,width:132,height:34))
    private let toggle = NSSwitch()
    private let nameField = NSTextField(labelWithString: "")
    private let warning = NSTextField(labelWithString: "")

    init(app: AppEntry, y: CGFloat) {
        self.app = app
        super.init(frame: NSRect(x:0,y:y,width:414,height:60))
        let icon = NSImageView(frame: NSRect(x:16,y:12,width:36,height:36))
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) {
            icon.image = NSWorkspace.shared.icon(forFile: url.path)
        }
        addSubview(icon)
        nameField.stringValue = app.name
        nameField.font = .systemFont(ofSize:14,weight:.medium)
        addSubview(nameField)
        warning.frame = NSRect(x:62,y:33,width:138,height:17)
        warning.font = .systemFont(ofSize:11)
        warning.textColor = .systemOrange
        warning.lineBreakMode = .byTruncatingTail
        addSubview(warning)
        caps.isBordered = false
        caps.target = self
        caps.action = #selector(record)
        caps.toolTip = "点击录制快捷键，按 Esc 取消"
        addSubview(caps)
        toggle.controlSize = .small
        toggle.sizeToFit()
        toggle.setFrameOrigin(NSPoint(x:375-toggle.frame.width/2,y:30-toggle.frame.height/2))
        toggle.setAccessibilityLabel("启用" + app.name)
        toggle.target = self
        toggle.action = #selector(enable)
        addSubview(toggle)
        menu = NSMenu()
        menu?.addItem(withTitle:"试用呼出",action:#selector(tryApp),keyEquivalent:"").target = self
        menu?.autoenablesItems = false
        app.shortcut.changed = { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    private func refresh() {
        let shortcut = app.shortcut
        toggle.state = shortcut.enabled ? .on : .off
        menu?.items.first?.isEnabled = shortcut.enabled
        nameField.frame = NSRect(x:62,y:shortcut.error.isEmpty ? 20 : 11,width:138,height:20)
        nameField.textColor = shortcut.enabled ? .labelColor : .secondaryLabelColor
        warning.stringValue = shortcut.error
        warning.toolTip = shortcut.error
        caps.title = shortcut.recording ? "按下组合键…" : shortcut.label
        caps.setAccessibilityLabel(app.name + " 快捷键 " + caps.title)
        caps.needsDisplay = true
    }
    @objc private func record() { beforeRecord?(); app.shortcut.record() }
    @objc private func enable() {
        app.shortcut.setEnabled(toggle.state == .on)
        if !app.shortcut.enabled { app.switcher.cancel() }
        refresh()
    }
    @objc private func tryApp() { app.shortcut.stop(); app.switcher.toggle() }
}

private final class ShortcutCaps: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let recording = title.hasPrefix("按下")
        let parts = recording ? [title] : title.map(String.init)
        let width: CGFloat = recording ? 128 : 23
        for (i,part) in parts.reversed().enumerated() {
            let rect = NSRect(x: bounds.width-width-CGFloat(i)*(width+3), y:4, width:width, height:25)
            let path = NSBezierPath(roundedRect:rect.insetBy(dx:0.5,dy:0.5),xRadius:6,yRadius:6)
            let ink = recording ? NSColor.controlAccentColor : NSColor.labelColor
            ink.withAlphaComponent(isHighlighted || recording ? 0.12 : 0.055).setFill()
            path.fill()
            ink.withAlphaComponent(0.12).setStroke()
            path.lineWidth = 0.6
            path.stroke()
            let text = NSAttributedString(string:part,attributes:[
                .font:NSFont.systemFont(ofSize:recording ? 12 : 14,weight:.medium),.foregroundColor:ink])
            text.draw(at:NSPoint(x:rect.midX-text.size().width/2,y:rect.midY-text.size().height/2))
        }
    }
}
