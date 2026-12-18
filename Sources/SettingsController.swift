/**
 * [INPUT]: AppEntry 的热键、NSWorkspace 图标、SystemOptions 与 KeyboardOptions，依赖 NSOpenPanel 选择应用
 * [OUTPUT]: 图文成组居中的添加按钮、可增删的应用列表、Hyper/Meh 键帽、聚焦与启用开关列、键盘增强设置
 * [POS]: 两页共用按六行列表确定的窗口尺寸，切页只切换内容，超出六行仅滚动列表
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import UniformTypeIdentifiers

class TopDownView: NSView {
    override var isFlipped: Bool { true }

    func divider(_ y: CGFloat, inset: CGFloat) {
        let line = NSBox(frame: NSRect(x: inset, y: y, width: bounds.width - inset - 16, height: 1))
        line.boxType = .separator
        addSubview(line)
    }
}

// --- 图文共用中心线，点击与辅助功能由原生按钮统一处理 ---
private final class AddApplicationContent: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func install(in button: NSButton) {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        icon.contentTintColor = .controlTextColor
        let label = NSTextField(labelWithString: "添加应用")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .controlTextColor
        button.setAccessibilityLabel(label.stringValue)
        label.setAccessibilityElement(false)
        icon.setAccessibilityElement(false)

        let content = AddApplicationContent(views: [icon, label])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 4
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
    }
}

// --- 卡片描边固定在内容之上，不参与鼠标命中和滚动 ---
private final class CardOutline: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

class SettingsSurface: TopDownView {
    func text(_ string: String, _ frame: NSRect, size: CGFloat = 13, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        field.frame = frame
        field.font = .systemFont(ofSize: size, weight: .medium)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        addSubview(field)
        return field
    }

    func styleCard() {
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        let outline = CardOutline(frame: bounds)
        outline.autoresizingMask = [.width, .height]
        outline.wantsLayer = true
        addSubview(outline, positioned: .above, relativeTo: nil)
        updateLayer()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }
}

// --- 表头和各行共用列中心，普通应用保留聚焦列的空间 ---
private enum Columns {
    static let width: CGFloat = 504
    static let shortcut: CGFloat = 264
    static let focus: CGFloat = 366
    static let enabled: CGFloat = 432
}

final class SettingsController: NSViewController {
    private var apps: [AppEntry]
    private let parentPID: pid_t
    private let requiresVerifiedParent: Bool
    private var options: SystemOptions?
    private var keyboard: KeyboardOptions?
    private var rowViews = [String: ApplicationRow]()
    private let launcherHeader = TopDownView(frame: NSRect(x: 20, y: 3, width: Columns.width, height: 48))
    private let settingsHeader = TopDownView(frame: NSRect(x: 20, y: 3, width: Columns.width, height: 48))
    private let list = SettingsSurface(frame: NSRect(x: 20, y: 54, width: Columns.width, height: 0))
    private let root = TopDownView()
    private let scroll = NSScrollView()
    private let rows = TopDownView()
    private let headerHeight: CGFloat = 38
    init(apps: [AppEntry], parentPID: pid_t = 0, requiresVerifiedParent: Bool = false) {
        self.apps = apps
        self.parentPID = parentPID
        self.requiresVerifiedParent = requiresVerifiedParent
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let heading = NSTextField(labelWithString: "应用快捷启动器")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.sizeToFit()
        heading.setFrameOrigin(NSPoint(x: 0, y: 23 - round(heading.frame.height / 2)))
        launcherHeader.addSubview(heading)
        let add = NSButton(title: "", target: self, action: #selector(addApplication))
        add.bezelStyle = .rounded
        add.frame = NSRect(x: Columns.width - 100, y: 9, width: 100, height: 28)
        AddApplicationContent.install(in: add)
        launcherHeader.addSubview(add)
        let settings = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")!,
                                target: self, action: #selector(showSettings))
        settings.frame = NSRect(x: add.frame.minX - 42, y: 9, width: 32, height: 28)
        settings.isBordered = false
        settings.toolTip = "设置"
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        launcherHeader.addSubview(settings)
        root.addSubview(launcherHeader)

        let back = NSButton(title: "返回", target: self, action: #selector(showLauncher))
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.isBordered = false
        back.keyEquivalent = "\u{1b}"
        back.keyEquivalentModifierMask = []
        back.frame = NSRect(x: 0, y: 9, width: 54, height: 28)
        settingsHeader.addSubview(back)
        let title = NSTextField(labelWithString: "设置")
        title.font = heading.font
        title.sizeToFit()
        title.setFrameOrigin(NSPoint(x: round((settingsHeader.bounds.width - title.frame.width) / 2), y: heading.frame.minY))
        settingsHeader.addSubview(title)
        root.addSubview(settingsHeader)

        _ = list.text("应用", NSRect(x: 16, y: 11, width: 80, height: 18), size: 12, secondary: true)
        for (title, center) in [("快捷键", Columns.shortcut), ("聚焦", Columns.focus), ("启用", Columns.enabled)] {
            let field = list.text(title, NSRect(x: center - 30, y: 11, width: 60, height: 18), size: 12, secondary: true)
            field.alignment = .center
            if center == Columns.focus { field.toolTip = "呼出应用时自动聚焦输入框" }
        }
        list.divider(headerHeight - 1, inset: 16)
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = rows
        list.addSubview(scroll)
        root.addSubview(list)
        view = root
        rebuildRows()
        list.styleCard()
        root.setFrameSize(NSSize(width: list.frame.maxX + 20, height: list.frame.maxY + 20))
        preferredContentSize = root.frame.size
        showLauncher()
    }

    private func ensureSettingsViews() {
        guard options == nil else { return }
        let sys = SystemOptions(frame: NSRect(x: 20, y: 54, width: Columns.width, height: 138))
        sys.parentPID = parentPID
        sys.requiresVerifiedParent = requiresVerifiedParent
        sys.configure()
        root.addSubview(sys)
        let kb = KeyboardOptions(frame: NSRect(x: 20, y: 208, width: Columns.width, height: 292))
        kb.configure()
        root.addSubview(kb)
        options = sys
        keyboard = kb
    }

    func refresh() {
        guard isViewLoaded, let options, !options.isHidden else { return }
        let trustedChanged = options.refresh()
        keyboard?.refresh(notify: trustedChanged)
    }

    func stopRecording() { apps.forEach { $0.shortcut.stop() } }
    func cancelUpdate() { options?.cancelUpdate() }

    @objc func showSettings() {
        stopRecording()
        showPage(settings: true)
        refresh()
    }

    func showUpdateCheck() {
        showSettings()
        options?.checkForUpdates(presentIfAvailable: true)
    }

    @objc func showLauncher() { showPage(settings: false) }

    private func showPage(settings: Bool) {
        if settings { ensureSettingsViews() }
        launcherHeader.isHidden = settings
        list.isHidden = settings
        settingsHeader.isHidden = !settings
        options?.isHidden = !settings
        keyboard?.isHidden = !settings
    }

    private func rebuildRows() {
        rows.subviews.forEach { $0.removeFromSuperview() }
        let liveIDs = Set(apps.map(\.id))
        for id in rowViews.keys where !liveIDs.contains(id) {
            rowViews.removeValue(forKey: id)
            ApplicationIcon.removeCached(id)
        }
        let visible = 6 * ApplicationRow.height
        let height = max(visible, CGFloat(apps.count) * ApplicationRow.height)
        list.frame.size.height = headerHeight + visible
        scroll.frame = NSRect(x: 0, y: headerHeight, width: list.bounds.width, height: visible)
        scroll.hasVerticalScroller = height > visible
        rows.frame = NSRect(x: 0, y: 0, width: list.bounds.width, height: height)
        if apps.isEmpty {
            let empty = NSTextField(labelWithString: "点击右上角「添加应用」设置第一个快捷键")
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.frame = NSRect(x: 0, y: height / 2 - 10, width: rows.bounds.width, height: 20)
            rows.addSubview(empty)
        }
        for (index, app) in apps.enumerated() {
            let y = CGFloat(index) * ApplicationRow.height
            if index > 0 { rows.divider(y, inset: 62) }
            let row: ApplicationRow
            if let existing = rowViews[app.id] {
                existing.frame.origin.y = y
                row = existing
            } else {
                let created = ApplicationRow(app: app, y: y)
                created.onRemove = { [weak self] in self?.remove(app) }
                created.onFocusChange = { [weak self] in
                    guard let self else { return }
                    AppEntry.save(self.apps)
                }
                created.beforeRecord = { [weak self] in self?.apps.filter { $0.id != app.id }.forEach { $0.shortcut.stop() } }
                rowViews[app.id] = created
                row = created
            }
            rows.addSubview(row)
        }
    }

    private func remove(_ app: AppEntry) {
        stopRecording()
        let alert = NSAlert()
        alert.messageText = "从启动器移除“\(app.name)”？"
        alert.informativeText = "将清除这项快捷键和聚焦设置，应用仍保留在 Mac 上。"
        alert.addButton(withTitle: "移除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        guard let window = root.window else { return }
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertFirstButtonReturn else { return }
            app.switcher.cancel()
            app.shortcut.remove()
            self.apps.removeAll { $0.id == app.id }
            AppEntry.save(self.apps)
            self.rebuildRows()
            self.showLauncher()
        }
    }

    @objc private func addApplication() {
        stopRecording()
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "添加"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              !apps.contains(where: { $0.id == bundleID }) else { return }
        let entry = AppEntry(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path))
        apps.append(entry)
        AppEntry.save(apps)
        rebuildRows()
        showLauncher()
        if let row = rows.subviews.last { row.scrollToVisible(row.bounds) }
    }
}

// --- 从系统图标预缩放到实际显示像素并缓存，避免每帧高质量重采样 ---
private final class ApplicationIcon: NSImageView {
    private static var cache = [String: NSImage]()

    static func removeCached(_ bundleID: String) {
        cache.removeValue(forKey: bundleID)
    }

    init(bundleID: String) {
        super.init(frame: NSRect(x: 14, y: ApplicationRow.height / 2 - 20, width: 40, height: 40))
        image = Self.icon(for: bundleID, size: bounds.size)
        imageScaling = .scaleProportionallyUpOrDown
    }

    private static func icon(for bundleID: String, size: NSSize) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let source = workspace.icon(forFile: url.path)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let px = max(Int(ceil(size.width * scale)), 80)
        let target = NSRect(x: 0, y: 0, width: px, height: px)
        var proposed = target
        let rendered: NSImage
        if let pixels = source.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
           let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(pixels, in: target)
            if let scaled = ctx.makeImage() {
                rendered = NSImage(cgImage: scaled, size: size)
            } else {
                rendered = NSImage(cgImage: pixels, size: size)
            }
        } else {
            rendered = source
        }
        cache[bundleID] = rendered
        return rendered
    }

    required init?(coder: NSCoder) { nil }
}

private final class ApplicationRow: TopDownView {
    static let height: CGFloat = 68
    let app: AppEntry
    var beforeRecord: (() -> Void)?
    var onRemove: (() -> Void)?
    var onFocusChange: (() -> Void)?
    private let focus = NSSwitch()
    private let caps = ShortcutCaps(frame: NSRect(x: Columns.shortcut - 66, y: 0, width: 132, height: 34))
    private let toggle = NSSwitch()
    private let nameField = NSTextField(labelWithString: "")
    private let warning = NSTextField(labelWithString: "")

    init(app: AppEntry, y: CGFloat) {
        self.app = app
        super.init(frame: NSRect(x:0,y:y,width:Columns.width,height:Self.height))
        addSubview(ApplicationIcon(bundleID: app.id))
        nameField.stringValue = app.name
        nameField.lineBreakMode = .byTruncatingTail
        nameField.toolTip = app.name
        nameField.font = .systemFont(ofSize:14,weight:.medium)
        nameField.frame = NSRect(x: 62, y: bounds.midY - 10, width: caps.frame.minX - 70, height: 20)
        addSubview(nameField)
        if app.switcher.focusProfile != nil {
            focus.state = app.switcher.focusEnabled ? .on : .off
            focus.toolTip = "呼出时自动聚焦主聊天框，需要在设置中授权辅助功能"
            focus.setAccessibilityLabel(app.name + " 自动聚焦输入框")
            installSwitch(focus, at: Columns.focus, action: #selector(changeFocus))
        }
        warning.frame = NSRect(x: caps.frame.minX, y: bounds.midY + 7, width: caps.frame.width, height: 17)
        warning.alignment = .center
        warning.font = .systemFont(ofSize:11)
        warning.textColor = .systemOrange
        warning.lineBreakMode = .byTruncatingTail
        addSubview(warning)
        caps.isBordered = false
        caps.target = self
        caps.action = #selector(record)
        caps.toolTip = "点击录制快捷键，按 Esc 取消"
        addSubview(caps)
        toggle.setAccessibilityLabel("启用" + app.name)
        installSwitch(toggle, at: Columns.enabled, action: #selector(enable))
        menu = NSMenu()
        menu?.addItem(withTitle:"试用呼出",action:#selector(tryApp),keyEquivalent:"").target = self
        menu?.addItem(.separator())
        menu?.addItem(withTitle:"从启动器移除…",action:#selector(removeApp),keyEquivalent:"").target = self
        menu?.autoenablesItems = false
        let more = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多操作")!,
                            target: self, action: #selector(showMenu(_:)))
        more.frame = NSRect(x: bounds.width - 40, y: bounds.midY - 14, width: 28, height: 28)
        more.isBordered = false
        more.contentTintColor = .secondaryLabelColor
        more.setAccessibilityLabel(app.name + " 更多操作")
        more.toolTip = "试用呼出或移除应用"
        addSubview(more)
        app.shortcut.changed = { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    private func installSwitch(_ control: NSSwitch, at center: CGFloat, action: Selector) {
        control.controlSize = .small
        control.sizeToFit()
        control.setFrameOrigin(NSPoint(x: center - control.frame.width / 2, y: bounds.midY - control.frame.height / 2))
        control.target = self
        control.action = action
        addSubview(control)
    }

    private func refresh() {
        let shortcut = app.shortcut
        toggle.state = shortcut.enabled ? .on : .off
        toggle.isEnabled = !shortcut.label.isEmpty
        menu?.items.first?.isEnabled = shortcut.enabled || shortcut.label.isEmpty
        caps.frame.origin.y = bounds.midY - caps.frame.height / 2 - (shortcut.error.isEmpty ? 0 : 10)
        nameField.textColor = shortcut.enabled || shortcut.label.isEmpty ? .labelColor : .secondaryLabelColor
        warning.stringValue = shortcut.error
        warning.toolTip = shortcut.error
        caps.title = shortcut.recording ? "按下组合键…" : (shortcut.label.isEmpty ? "录制快捷键" : shortcut.label)
        caps.setAccessibilityLabel(app.name + " 快捷键 " + caps.title)
        caps.toolTip = shortcut.label.isEmpty ? "点击录制快捷键，按 Esc 取消" : shortcut.label + " · 点击重新录制"
        caps.needsDisplay = true
    }
    @objc private func showMenu(_ sender: NSButton) {
        menu?.popUp(positioning: nil, at: NSPoint(x: sender.frame.minX, y: sender.frame.maxY), in: self)
    }
    @objc private func removeApp() { onRemove?() }
    @objc private func changeFocus() {
        app.switcher.focusEnabled = focus.state == .on
        onFocusChange?()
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
        let prompt = recording || title == "录制快捷键"
        let parts: [String]
        if prompt { parts = [title] }
        else if title.hasPrefix("⌃⌥⇧⌘") { parts = ["Hyper", String(title.dropFirst(4))] }
        else if title.hasPrefix("⌃⌥⇧") { parts = ["Meh", String(title.dropFirst(3))] }
        else { parts = title.map(String.init) }
        let widths: [CGFloat] = parts.map { prompt ? 128 : ($0 == "Hyper" ? 56 : ($0 == "Meh" ? 44 : 23)) }
        var x = round((bounds.width - widths.reduce(0,+) - CGFloat(parts.count - 1)*3) / 2)
        let ink = recording ? NSColor.controlAccentColor : NSColor.labelColor
        let font = NSFont.systemFont(ofSize: prompt ? 12 : 14, weight: .medium)
        let fill = ink.withAlphaComponent(isHighlighted || recording ? 0.12 : 0.055)
        let stroke = ink.withAlphaComponent(0.12)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        for (part, width) in zip(parts, widths) {
            let rect = NSRect(x: x, y: 4, width: width, height: 25)
            x += width + 3
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 0.6
            path.stroke()
            let text = NSAttributedString(string: part, attributes: attrs)
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }
}
