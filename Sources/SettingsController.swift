/**
 * [INPUT]: AppEntry 的热键、NSWorkspace 图标、SettingsShell 液态玻璃侧边栏与页面容器、SystemOptions、KeyboardOptions 与 ScreenKeySettingsView，依赖 NSOpenPanel 选择应用
 * [OUTPUT]: 基于 NSSplitViewController 的原生四分区 macOS 设置窗口（通用、快捷启动、键盘增强、按键显示）、图文成组居中的添加按钮与可增删的应用快捷键列表
 * [POS]: 协调原生液态玻璃侧边栏与四个分区视图的懒加载、刷新生命周期及窗口交接接口，不复制偏好状态
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import UniformTypeIdentifiers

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

// --- 表头和各行共用列中心，普通应用保留聚焦列的空间 ---
private enum Columns {
    static let width: CGFloat = SettingsLayout.contentWidth
    static let shortcut: CGFloat = 264
    static let focus: CGFloat = 366
    static let enabled: CGFloat = 432
}

final class SettingsController: NSSplitViewController {
    private var apps: [AppEntry]
    private let parentPID: pid_t
    private let requiresVerifiedParent: Bool
    private var currentSection: SettingsSection = .general
    private var lastTrusted: Bool?

    private let sidebarController = SettingsSidebarViewController()
    private let detailController = SettingsDetailViewController()

    private var options: SystemOptions?
    private var generalPage: SettingsScrollPage?
    private var keyboard: KeyboardOptions?
    private var keyboardPage: SettingsScrollPage?
    private var screenKey: ScreenKeySettingsView?
    private var screenKeyPage: SettingsScrollPage?

    private let launcherPage = TopDownView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let list = SettingsSurface(frame: NSRect(x: SettingsLayout.horizontalPadding, y: SettingsLayout.topPadding, width: Columns.width, height: 0))
    private let scroll = NSScrollView()
    private let rows = TopDownView()
    private var rowViews = [String: ApplicationRow]()
    private let headerHeight: CGFloat = 38

    init(apps: [AppEntry], parentPID: pid_t = 0, requiresVerifiedParent: Bool = false) {
        self.apps = apps
        self.parentPID = parentPID
        self.requiresVerifiedParent = requiresVerifiedParent
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        sidebarController.onSelect = { [weak self] section in
            self?.selectSection(section)
        }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.canCollapse = false
        sidebarItem.canCollapseFromWindowResize = false
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.minimumThickness = SettingsLayout.sidebarWidth
        sidebarItem.maximumThickness = SettingsLayout.sidebarWidth
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.titlebarSeparatorStyle = .none

        let detailItem = NSSplitViewItem(viewController: detailController)
        detailItem.canCollapse = false
        detailItem.titlebarSeparatorStyle = .none
        if #available(macOS 26.0, *) {
            detailItem.automaticallyAdjustsSafeAreaInsets = true
        }

        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)

        _ = detailController.view
        detailController.view.heightAnchor.constraint(equalToConstant: SettingsLayout.windowHeight).isActive = true
        preferredContentSize = NSSize(width: SettingsLayout.windowWidth, height: SettingsLayout.windowHeight)

        configureLauncherPage()
        selectSection(.general)
    }

    private func configureLauncherPage() {
        addButton.bezelStyle = .rounded
        addButton.frame = NSRect(x: 0, y: 0, width: 100, height: 28)
        addButton.target = self
        addButton.action = #selector(addApplication)
        AddApplicationContent.install(in: addButton)

        launcherPage.frame = detailController.bodyBounds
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
        launcherPage.addSubview(list)
        rebuildRows()
        list.styleCard()
    }

    private func ensureGeneralPage() -> SettingsScrollPage {
        if let generalPage { return generalPage }
        let sys = SystemOptions(frame: NSRect(x: 0, y: 0, width: SettingsLayout.contentWidth, height: 400))
        sys.parentPID = parentPID
        sys.requiresVerifiedParent = requiresVerifiedParent
        sys.configure()
        let page = SettingsScrollPage(frame: detailController.bodyBounds, content: sys, contentHeight: sys.preferredHeight)
        options = sys
        generalPage = page
        return page
    }

    private func ensureKeyboardPage() -> SettingsScrollPage {
        if let keyboardPage { return keyboardPage }
        let kb = KeyboardOptions(frame: NSRect(x: 0, y: 0, width: SettingsLayout.contentWidth, height: 296))
        kb.configure()
        let page = SettingsScrollPage(frame: detailController.bodyBounds, content: kb, contentHeight: kb.preferredHeight)
        keyboard = kb
        keyboardPage = page
        return page
    }

    private func ensureScreenKeyPage() -> SettingsScrollPage {
        if let screenKeyPage { return screenKeyPage }
        let view = ScreenKeySettingsView(frame: NSRect(
            x: 0,
            y: 0,
            width: SettingsLayout.contentWidth,
            height: ScreenKeySettingsView.preferredHeight
        ))
        let page = SettingsScrollPage(frame: detailController.bodyBounds, content: view, contentHeight: ScreenKeySettingsView.preferredHeight)
        screenKey = view
        screenKeyPage = page
        return page
    }

    func selectSection(_ section: SettingsSection) {
        stopRecording()
        currentSection = section
        sidebarController.select(section)

        switch section {
        case .general:
            let page = ensureGeneralPage()
            detailController.display(section: .general, body: page)
        case .launcher:
            detailController.display(section: .launcher, body: launcherPage, accessory: addButton)
        case .keyboard:
            let page = ensureKeyboardPage()
            detailController.display(section: .keyboard, body: page)
        case .screenKey:
            let page = ensureScreenKeyPage()
            detailController.display(section: .screenKey, body: page)
        }
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        let trusted = AXIsProcessTrusted()
        let trustedChanged = lastTrusted != nil && lastTrusted != trusted
        lastTrusted = trusted

        switch currentSection {
        case .general:
            let optionsTrustedChanged = options?.refresh() ?? false
            if trustedChanged || optionsTrustedChanged {
                notifyKeyboardAfterAccessibilityChange()
            }
        case .launcher:
            if trustedChanged {
                notifyKeyboardAfterAccessibilityChange()
            }
        case .keyboard:
            keyboard?.refresh(notify: trustedChanged)
        case .screenKey:
            screenKey?.refresh()
            if trustedChanged {
                notifyKeyboardAfterAccessibilityChange()
            }
        }
    }

    private func notifyKeyboardAfterAccessibilityChange() {
        if let keyboard {
            keyboard.refresh(notify: true)
        } else {
            DistributedNotificationCenter.default().postNotificationName(KeyFeature.changed, object: nil,
                userInfo: nil, deliverImmediately: true)
        }
    }

    func stopRecording() { apps.forEach { $0.shortcut.stop() } }
    func cancelUpdate() { options?.cancelUpdate() }

    @objc func showSettings() {
        selectSection(.general)
    }

    func showUpdateCheck() {
        selectSection(.general)
        options?.checkForUpdates(presentIfAvailable: true)
    }

    @objc func showLauncher() {
        selectSection(.launcher)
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
        guard let window = view.window else { return }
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
        super.init(frame: NSRect(x: 0, y: y, width: Columns.width, height: Self.height))
        addSubview(ApplicationIcon(bundleID: app.id))
        nameField.stringValue = app.name
        nameField.lineBreakMode = .byTruncatingTail
        nameField.toolTip = app.name
        nameField.font = .systemFont(ofSize: 14, weight: .medium)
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
        warning.font = .systemFont(ofSize: 11)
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
        menu?.addItem(withTitle: "试用呼出", action: #selector(tryApp), keyEquivalent: "").target = self
        menu?.addItem(.separator())
        menu?.addItem(withTitle: "从启动器移除…", action: #selector(removeApp), keyEquivalent: "").target = self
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
        var x = round((bounds.width - widths.reduce(0, +) - CGFloat(parts.count - 1) * 3) / 2)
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
