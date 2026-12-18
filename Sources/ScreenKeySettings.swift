/**
 * [INPUT]: ScreenKeyPreferences、Input Monitoring 状态、分布式状态通知、onOpenGeneralSettings 导航回调与 AppKit/SwiftUI 原生控件
 * [OUTPUT]: 独立 ScreenKeySettingsView 及原生 macOS Grouped Form 版本的 ScreenKeySettingsFormView（仅未授权时引导前往通用页，已授权时隐藏权限行）
 * [POS]: 直接读写 ScreenKeyPreferences 且不在按键显示页直接请求权限（通用页为输入监控唯一管理入口）；页面可见期间轮询权限状态并订阅分布式通知
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import SwiftUI

final class ScreenKeySettingsView: NSView {
    static let preferredHeight: CGFloat = 400

    private let enableSwitch = NSSwitch()
    private let permissionStatus = NSTextField(labelWithString: "")
    private let permissionButton = NSButton(title: "打开输入监控设置", target: nil, action: nil)
    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let visualizerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fontSlider = NSSlider(value: 34, minValue: 20, maxValue: 72, target: nil, action: nil)
    private let fontValue = NSTextField(labelWithString: "34 pt")
    private let mouseSwitch = NSSwitch()
    private let bezelSwitch = NSSwitch()
    private let textColorWell = NSColorWell()
    private let bezelColorWell = NSColorWell()
    private let lingerSlider = NSSlider(value: 1.2, minValue: 0.2, maxValue: 3, target: nil, action: nil)
    private let lingerValue = NSTextField(labelWithString: "1.2 秒")
    private let fadeSlider = NSSlider(value: 0.35, minValue: 0.1, maxValue: 2, target: nil, action: nil)
    private let fadeValue = NSTextField(labelWithString: "0.4 秒")
    private let shortcutModifiers = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shortcutKey = NSPopUpButton(frame: .zero, pullsDown: false)
    private let message = NSTextField(labelWithString: "")
    private var permissionTimer: Timer?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        permissionTimer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        permissionTimer?.invalidate()
        permissionTimer = nil
        guard window != nil else { return }
        refresh()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshPermission() }
    }

    @objc func refresh() {
        enableSwitch.state = ScreenKeyPreferences.enabled ? .on : .off
        mouseSwitch.state = ScreenKeyPreferences.mouseClicks ? .on : .off
        bezelSwitch.state = ScreenKeyPreferences.bezelEnabled ? .on : .off
        if let item = modePopup.itemArray.first(where: { $0.representedObject as? String == ScreenKeyPreferences.mode.rawValue }) {
            modePopup.select(item)
        }
        if let item = visualizerPopup.itemArray.first(where: { $0.representedObject as? String == ScreenKeyPreferences.visualizer.rawValue }) {
            visualizerPopup.select(item)
        }
        fontSlider.doubleValue = Double(ScreenKeyPreferences.fontSize)
        fontValue.stringValue = "\(Int(ScreenKeyPreferences.fontSize)) pt"
        textColorWell.color = ScreenKeyPreferences.textColor
        bezelColorWell.color = ScreenKeyPreferences.bezelColor
        lingerSlider.doubleValue = ScreenKeyPreferences.linger
        lingerValue.stringValue = String(format: "%.1f 秒", ScreenKeyPreferences.linger)
        fadeSlider.doubleValue = ScreenKeyPreferences.fade
        fadeValue.stringValue = String(format: "%.1f 秒", ScreenKeyPreferences.fade)
        if let shortcut = ScreenKeyPreferences.toggleShortcut() {
            if let item = shortcutModifiers.itemArray.first(where: { $0.representedObject as? UInt32 == shortcut.modifiers }) {
                shortcutModifiers.select(item)
            }
            if let item = shortcutKey.itemArray.first(where: { $0.representedObject as? UInt32 == shortcut.key }) {
                shortcutKey.select(item)
            }
        }
        refreshPermission()
    }

    private func configure() {
        let heading = label("浮层与快捷键", size: 12, weight: .semibold, secondary: true)
        heading.frame = NSRect(x: 2, y: 4, width: 160, height: 18)
        addSubview(heading)

        let card = ScreenKeySettingsCard(frame: NSRect(x: 0, y: 28, width: bounds.width, height: bounds.height - 28))
        card.wantsLayer = true
        addSubview(card)

        enableSwitch.frame = NSRect(x: 16, y: 11, width: 40, height: 24)
        enableSwitch.target = self
        enableSwitch.action = #selector(changeEnabled)
        enableSwitch.setAccessibilityLabel("启用屏幕按键显示")
        card.addSubview(enableSwitch)
        let enableLabel = label("启用屏幕键显示", size: 13, weight: .medium)
        enableLabel.frame = NSRect(x: 64, y: 12, width: 190, height: 20)
        card.addSubview(enableLabel)

        permissionStatus.frame = NSRect(x: 16, y: 43, width: bounds.width - 178, height: 18)
        permissionStatus.font = .systemFont(ofSize: 11)
        permissionStatus.lineBreakMode = .byTruncatingTail
        card.addSubview(permissionStatus)
        permissionButton.bezelStyle = .rounded
        permissionButton.controlSize = .small
        permissionButton.frame = NSRect(x: bounds.width - 158, y: 39, width: 142, height: 26)
        permissionButton.target = self
        permissionButton.action = #selector(openPermissionSettings)
        permissionButton.setAccessibilityLabel("打开输入监控系统设置")
        card.addSubview(permissionButton)
        divider(in: card, y: 74)

        let modeTitle = label("显示哪些按键", size: 11, weight: .regular, secondary: true)
        modeTitle.frame = NSRect(x: 16, y: 84, width: 190, height: 16)
        card.addSubview(modeTitle)
        configurePopup(modePopup, titles: ScreenKeyDisplayMode.allCases.map(\.title), values: ScreenKeyDisplayMode.allCases.map(\.rawValue))
        modePopup.frame = NSRect(x: 16, y: 101, width: 224, height: 26)
        modePopup.target = self
        modePopup.action = #selector(changeDisplayMode)
        modePopup.setAccessibilityLabel("按键显示筛选模式")
        card.addSubview(modePopup)

        let visualizerTitle = label("可视化样式", size: 11, weight: .regular, secondary: true)
        visualizerTitle.frame = NSRect(x: 260, y: 84, width: 180, height: 16)
        card.addSubview(visualizerTitle)
        configurePopup(visualizerPopup, titles: ScreenKeyVisualizer.allCases.map(\.title), values: ScreenKeyVisualizer.allCases.map(\.rawValue))
        visualizerPopup.frame = NSRect(x: 260, y: 101, width: 224, height: 26)
        visualizerPopup.target = self
        visualizerPopup.action = #selector(changeVisualizer)
        visualizerPopup.setAccessibilityLabel("按键浮层样式")
        card.addSubview(visualizerPopup)

        let fontTitle = label("字体大小", size: 11, weight: .regular, secondary: true)
        fontTitle.frame = NSRect(x: 16, y: 139, width: 90, height: 16)
        card.addSubview(fontTitle)
        fontSlider.frame = NSRect(x: 97, y: 133, width: 330, height: 24)
        fontSlider.target = self
        fontSlider.action = #selector(changeFont)
        fontSlider.setAccessibilityLabel("浮层字体大小")
        card.addSubview(fontSlider)
        fontValue.frame = NSRect(x: 430, y: 137, width: 54, height: 18)
        fontValue.alignment = .right
        fontValue.font = .systemFont(ofSize: 11)
        card.addSubview(fontValue)

        mouseSwitch.frame = NSRect(x: 16, y: 169, width: 38, height: 22)
        mouseSwitch.controlSize = .small
        mouseSwitch.target = self
        mouseSwitch.action = #selector(changeMouse)
        mouseSwitch.setAccessibilityLabel("显示鼠标点击")
        card.addSubview(mouseSwitch)
        let mouseLabel = label("显示鼠标点击", size: 12)
        mouseLabel.frame = NSRect(x: 58, y: 170, width: 150, height: 20)
        card.addSubview(mouseLabel)
        bezelSwitch.frame = NSRect(x: 260, y: 169, width: 38, height: 22)
        bezelSwitch.controlSize = .small
        bezelSwitch.target = self
        bezelSwitch.action = #selector(changeBezel)
        bezelSwitch.setAccessibilityLabel("显示浮层背景")
        card.addSubview(bezelSwitch)
        let bezelLabel = label("显示浮层背景", size: 12)
        bezelLabel.frame = NSRect(x: 302, y: 170, width: 160, height: 20)
        card.addSubview(bezelLabel)

        let textLabel = label("文字颜色", size: 11, weight: .regular, secondary: true)
        textLabel.frame = NSRect(x: 16, y: 207, width: 86, height: 18)
        card.addSubview(textLabel)
        textColorWell.frame = NSRect(x: 94, y: 201, width: 52, height: 28)
        textColorWell.target = self
        textColorWell.action = #selector(changeTextColor)
        textColorWell.setAccessibilityLabel("按键文字颜色")
        card.addSubview(textColorWell)
        let bezelColorLabel = label("背景颜色", size: 11, weight: .regular, secondary: true)
        bezelColorLabel.frame = NSRect(x: 260, y: 207, width: 86, height: 18)
        card.addSubview(bezelColorLabel)
        bezelColorWell.frame = NSRect(x: 338, y: 201, width: 52, height: 28)
        bezelColorWell.target = self
        bezelColorWell.action = #selector(changeBezelColor)
        bezelColorWell.setAccessibilityLabel("浮层背景颜色")
        card.addSubview(bezelColorWell)

        divider(in: card, y: 238)
        let lingerTitle = label("停留", size: 11, weight: .regular, secondary: true)
        lingerTitle.frame = NSRect(x: 16, y: 251, width: 46, height: 18)
        card.addSubview(lingerTitle)
        lingerSlider.frame = NSRect(x: 58, y: 246, width: 367, height: 24)
        lingerSlider.target = self
        lingerSlider.action = #selector(changeLinger)
        lingerSlider.setAccessibilityLabel("按键停留时间")
        card.addSubview(lingerSlider)
        lingerValue.frame = NSRect(x: 430, y: 251, width: 54, height: 18)
        lingerValue.alignment = .right
        lingerValue.font = .systemFont(ofSize: 11)
        card.addSubview(lingerValue)

        let fadeTitle = label("淡出", size: 11, weight: .regular, secondary: true)
        fadeTitle.frame = NSRect(x: 16, y: 285, width: 46, height: 18)
        card.addSubview(fadeTitle)
        fadeSlider.frame = NSRect(x: 58, y: 280, width: 367, height: 24)
        fadeSlider.target = self
        fadeSlider.action = #selector(changeFade)
        fadeSlider.setAccessibilityLabel("按键淡出时间")
        card.addSubview(fadeSlider)
        fadeValue.frame = NSRect(x: 430, y: 285, width: 54, height: 18)
        fadeValue.alignment = .right
        fadeValue.font = .systemFont(ofSize: 11)
        card.addSubview(fadeValue)

        let shortcutTitle = label("全局切换", size: 11, weight: .regular, secondary: true)
        shortcutTitle.frame = NSRect(x: 16, y: 324, width: 70, height: 18)
        card.addSubview(shortcutTitle)
        let modifierChoices: [(String, UInt32)] = [
            ("⌃", UInt32(controlKey)), ("⌥", UInt32(optionKey)), ("⌘", UInt32(cmdKey)),
            ("⌃⌥", UInt32(controlKey | optionKey)), ("⌃⌘", UInt32(controlKey | cmdKey)),
            ("⌥⌘", UInt32(optionKey | cmdKey)), ("⌃⌥⌘", UInt32(controlKey | optionKey | cmdKey)),
            ("⇧⌃", UInt32(shiftKey | controlKey)), ("⇧⌥", UInt32(shiftKey | optionKey)),
            ("⇧⌘", UInt32(shiftKey | cmdKey)), ("⇧⌃⌥", UInt32(shiftKey | controlKey | optionKey)),
            ("⇧⌃⌘", UInt32(shiftKey | controlKey | cmdKey)), ("⇧⌥⌘", UInt32(shiftKey | optionKey | cmdKey)),
            ("⇧⌃⌥⌘", UInt32(shiftKey | controlKey | optionKey | cmdKey))
        ]
        for (title, modifiers) in modifierChoices {
            shortcutModifiers.addItem(withTitle: title)
            shortcutModifiers.lastItem?.representedObject = modifiers
        }
        for (code, title) in ScreenKeyKeyLabels.shortcutKeys {
            shortcutKey.addItem(withTitle: title)
            shortcutKey.lastItem?.representedObject = code
        }
        shortcutModifiers.frame = NSRect(x: 88, y: 320, width: 126, height: 26)
        shortcutModifiers.target = self
        shortcutModifiers.action = #selector(changeToggleShortcut)
        shortcutModifiers.setAccessibilityLabel("全局切换快捷键的修饰键")
        card.addSubview(shortcutModifiers)
        shortcutKey.frame = NSRect(x: 222, y: 320, width: 82, height: 26)
        shortcutKey.target = self
        shortcutKey.action = #selector(changeToggleShortcut)
        shortcutKey.setAccessibilityLabel("全局切换快捷键的按键")
        card.addSubview(shortcutKey)
        let shortcutHelp = label("只保存所选组合", size: 11, weight: .regular, secondary: true)
        shortcutHelp.frame = NSRect(x: 314, y: 324, width: 160, height: 18)
        card.addSubview(shortcutHelp)
        message.frame = NSRect(x: 16, y: 350, width: bounds.width - 32, height: 16)
        message.font = .systemFont(ofSize: 10)
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        card.addSubview(message)

        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(refresh), name: ScreenKeyPreferences.changed, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: ScreenKeyPreferences.statusChanged, object: nil)
    }

    private func refreshPermission() {
        let permission = ScreenKeyPermission.current
        if IsSecureEventInputEnabled() {
            permissionStatus.stringValue = "安全输入期间自动暂停监听并清空浮层。"
            permissionStatus.textColor = .systemOrange
        } else if permission == .granted {
            permissionStatus.stringValue = ScreenKeyPreferences.enabled
                ? "输入监控已授权，启用后仅在屏幕短暂显示按键。"
                : "输入监控已授权。关闭功能时不会监听按键。"
            permissionStatus.textColor = .systemGreen
        } else {
            permissionStatus.stringValue = "输入监控\(permission.title)。只有启用并授权后才会监听。"
            permissionStatus.textColor = permission == .denied ? .systemOrange : .secondaryLabelColor
        }
        permissionButton.title = permission == .granted ? "打开输入监控设置" : "请求 / 管理授权"
        permissionButton.isEnabled = true
    }

    private func divider(in view: NSView, y: CGFloat) {
        let line = NSBox(frame: NSRect(x: 16, y: y, width: bounds.width - 32, height: 1))
        line.boxType = .separator
        view.addSubview(line)
    }

    private func label(_ value: String, size: CGFloat, weight: NSFont.Weight = .medium, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        return field
    }

    private func configurePopup(_ popup: NSPopUpButton, titles: [String], values: [String]) {
        for (title, value) in zip(titles, values) {
            popup.addItem(withTitle: title)
            popup.lastItem?.representedObject = value
        }
    }

    @objc private func changeEnabled() {
        ScreenKeyPreferences.setEnabled(enableSwitch.state == .on)
        refreshPermission()
    }

    @objc private func openPermissionSettings() {
        if ScreenKeyPermission.current != .unknown {
            ScreenKeyPermission.openSettings()
        } else {
            ScreenKeyPermission.request()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.refreshPermission()
                if ScreenKeyPermission.current != .granted { ScreenKeyPermission.openSettings() }
            }
        }
    }

    @objc private func changeDisplayMode() {
        guard let value = modePopup.selectedItem?.representedObject as? String else { return }
        ScreenKeyPreferences.set(value, for: "mode")
    }

    @objc private func changeVisualizer() {
        guard let value = visualizerPopup.selectedItem?.representedObject as? String else { return }
        ScreenKeyPreferences.set(value, for: "visualizer")
    }

    @objc private func changeFont() {
        let value = fontSlider.doubleValue
        ScreenKeyPreferences.set(value, for: "fontSize")
        fontValue.stringValue = "\(Int(value)) pt"
    }

    @objc private func changeMouse() { ScreenKeyPreferences.set(mouseSwitch.state == .on, for: "mouseClicks") }
    @objc private func changeBezel() { ScreenKeyPreferences.set(bezelSwitch.state == .on, for: "bezelEnabled") }
    @objc private func changeTextColor() { ScreenKeyPreferences.saveColor(textColorWell.color, for: "textColor") }
    @objc private func changeBezelColor() { ScreenKeyPreferences.saveColor(bezelColorWell.color, for: "bezelColor") }

    @objc private func changeLinger() {
        let value = lingerSlider.doubleValue
        ScreenKeyPreferences.set(value, for: "linger")
        lingerValue.stringValue = String(format: "%.1f 秒", value)
    }

    @objc private func changeFade() {
        let value = fadeSlider.doubleValue
        ScreenKeyPreferences.set(value, for: "fade")
        fadeValue.stringValue = String(format: "%.1f 秒", value)
    }

    @objc private func changeToggleShortcut() {
        guard let key = shortcutKey.selectedItem?.representedObject as? UInt32,
              let modifiers = shortcutModifiers.selectedItem?.representedObject as? UInt32 else { return }
        ScreenKeyPreferences.saveToggleShortcut(key: key, modifiers: modifiers)
        message.stringValue = "全局切换快捷键已保存；只保留所选键位与修饰键。"
    }
}

private final class ScreenKeySettingsCard: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

// MARK: - 原生 SwiftUI Grouped Form 按键显示设置（与 ScreenKeyPreferences 单一数据源同步）

final class ScreenKeySettingsStore: ObservableObject {
    static let modifierChoices: [(title: String, value: UInt32)] = [
        ("⌃", UInt32(controlKey)), ("⌥", UInt32(optionKey)), ("⌘", UInt32(cmdKey)),
        ("⌃⌥", UInt32(controlKey | optionKey)), ("⌃⌘", UInt32(controlKey | cmdKey)),
        ("⌥⌘", UInt32(optionKey | cmdKey)), ("⌃⌥⌘", UInt32(controlKey | optionKey | cmdKey)),
        ("⇧⌃", UInt32(shiftKey | controlKey)), ("⇧⌥", UInt32(shiftKey | optionKey)),
        ("⇧⌘", UInt32(shiftKey | cmdKey)), ("⇧⌃⌥", UInt32(shiftKey | controlKey | optionKey)),
        ("⇧⌃⌘", UInt32(shiftKey | controlKey | cmdKey)), ("⇧⌥⌘", UInt32(shiftKey | optionKey | cmdKey)),
        ("⇧⌃⌥⌘", UInt32(shiftKey | controlKey | optionKey | cmdKey))
    ]

    @Published var enabled = false
    @Published var mode: ScreenKeyDisplayMode = .commandOnly
    @Published var visualizer: ScreenKeyVisualizer = .default
    @Published var fontSize: Double = 34
    @Published var mouseClicks = false
    @Published var bezelEnabled = true
    @Published var textColor: Color = .white
    @Published var bezelColor: Color = Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 0.88))
    @Published var linger: Double = 1.2
    @Published var fade: Double = 0.35
    @Published var toggleModifiers: UInt32? = UInt32(controlKey | optionKey | cmdKey)
    @Published var toggleKey: UInt32? = UInt32(kVK_ANSI_K)
    @Published var recordingShortcut = false
    @Published var shortcutError = ""
    @Published var permission: ScreenKeyPermission = .unknown
    @Published var secureInputEnabled = false
    @Published var shortcutMessage = ""

    private var permissionTimer: Timer?
    private var shortcutMonitor: Any?

    var hasToggleShortcut: Bool {
        toggleKey != nil && toggleModifiers != nil
    }

    var toggleShortcutLabel: String {
        guard let toggleKey, let toggleModifiers else { return "" }
        var text = ""
        if toggleModifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if toggleModifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if toggleModifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if toggleModifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        let keyLabel = ScreenKeyKeyLabels.label(for: Int(toggleKey), flags: []).uppercased()
        return text + keyLabel
    }

    init() {
        refresh()
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(refresh), name: ScreenKeyPreferences.changed, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: ScreenKeyPreferences.statusChanged, object: nil)
    }

    deinit {
        stopRecordingToggleShortcut()
        stopPermissionPolling()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func toggleShortcutRecording() {
        if recordingShortcut {
            stopRecordingToggleShortcut()
            return
        }
        shortcutError = ""
        shortcutMessage = ""
        recordingShortcut = true
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                self.stopRecordingToggleShortcut()
                return nil
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                self.clearToggleShortcut()
                return nil
            }
            let flags = event.modifierFlags
            let modDefs: [(NSEvent.ModifierFlags, Int)] = [
                (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)
            ]
            let active = modDefs.filter { flags.contains($0.0) }
            guard !flags.intersection([.control, .option, .command]).isEmpty,
                  let key = event.characters(byApplyingModifiers: [])?.uppercased(),
                  key.utf8.count == 1,
                  let byte = key.utf8.first,
                  (65...90).contains(byte) || (48...57).contains(byte) else {
                self.shortcutError = "请按 ⌃、⌥ 或 ⌘ 加字母或数字，可叠加 ⇧"
                return nil
            }
            let code = UInt32(event.keyCode)
            let modifiers = UInt32(active.reduce(0) { $0 | $1.1 })
            self.stopRecordingToggleShortcut()
            self.setToggleShortcut(key: code, modifiers: modifiers)
            return nil
        }
    }

    func stopRecordingToggleShortcut() {
        if let shortcutMonitor {
            NSEvent.removeMonitor(shortcutMonitor)
        }
        shortcutMonitor = nil
        if recordingShortcut {
            recordingShortcut = false
        }
    }

    func startPermissionPolling() {
        refresh()
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshPermission()
        }
    }

    func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    @objc func refresh() {
        let apply = { [weak self] in
            guard let self else { return }
            self.enabled = ScreenKeyPreferences.enabled
            self.mode = ScreenKeyPreferences.mode
            self.visualizer = ScreenKeyPreferences.visualizer
            self.fontSize = Double(ScreenKeyPreferences.fontSize)
            self.mouseClicks = ScreenKeyPreferences.mouseClicks
            self.bezelEnabled = ScreenKeyPreferences.bezelEnabled
            self.textColor = Color(nsColor: ScreenKeyPreferences.textColor)
            self.bezelColor = Color(nsColor: ScreenKeyPreferences.bezelColor)
            self.linger = ScreenKeyPreferences.linger
            self.fade = ScreenKeyPreferences.fade
            let shortcut = ScreenKeyPreferences.toggleShortcut()
            self.toggleModifiers = shortcut?.modifiers
            self.toggleKey = shortcut?.key
            self.refreshPermission()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func refreshPermission() {
        permission = ScreenKeyPermission.current
        secureInputEnabled = IsSecureEventInputEnabled()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        ScreenKeyPreferences.setEnabled(value, requestPermission: false)
        refreshPermission()
    }

    func setMode(_ value: ScreenKeyDisplayMode) {
        mode = value
        ScreenKeyPreferences.set(value.rawValue, for: "mode")
    }

    func setVisualizer(_ value: ScreenKeyVisualizer) {
        visualizer = value
        ScreenKeyPreferences.set(value.rawValue, for: "visualizer")
    }

    func setFontSize(_ value: Double) {
        fontSize = value
        ScreenKeyPreferences.set(value, for: "fontSize")
    }

    func setMouseClicks(_ value: Bool) {
        mouseClicks = value
        ScreenKeyPreferences.set(value, for: "mouseClicks")
    }

    func setBezelEnabled(_ value: Bool) {
        bezelEnabled = value
        ScreenKeyPreferences.set(value, for: "bezelEnabled")
    }

    func setTextColor(_ color: Color) {
        textColor = color
        ScreenKeyPreferences.saveColor(NSColor(color), for: "textColor")
    }

    func setBezelColor(_ color: Color) {
        bezelColor = color
        ScreenKeyPreferences.saveColor(NSColor(color), for: "bezelColor")
    }

    func setLinger(_ value: Double) {
        linger = value
        ScreenKeyPreferences.set(value, for: "linger")
    }

    func setFade(_ value: Double) {
        fade = value
        ScreenKeyPreferences.set(value, for: "fade")
    }

    func setToggleShortcut(key: UInt32, modifiers: UInt32) {
        toggleKey = key
        toggleModifiers = modifiers
        shortcutError = ""
        ScreenKeyPreferences.saveToggleShortcut(key: key, modifiers: modifiers)
        shortcutMessage = "全局切换快捷键已更新。"
    }

    func clearToggleShortcut() {
        stopRecordingToggleShortcut()
        toggleKey = nil
        toggleModifiers = nil
        enabled = false
        shortcutError = ""
        ScreenKeyPreferences.clearToggleShortcut()
        shortcutMessage = "已清空快捷键，屏幕键显示已关闭。"
    }
}

struct ScreenKeySettingsFormView: View {
    @ObservedObject var store: ScreenKeySettingsStore
    let onOpenGeneralSettings: () -> Void

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全局切换快捷键")
                            .font(.body)
                            .foregroundStyle(.primary)
                        if !store.shortcutError.isEmpty {
                            Text(store.shortcutError)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if store.hasToggleShortcut {
                            Text("按下快捷键或在菜单栏中开启 / 关闭屏幕键显示")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("未设置快捷键，屏幕键显示已关闭；录制组合键后即可启用")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 10)
                    ShortcutCapsRepresentable(
                        appName: "屏幕键显示",
                        title: store.recordingShortcut
                            ? "按下组合键…"
                            : (store.hasToggleShortcut ? store.toggleShortcutLabel : "录制快捷键"),
                        tooltip: store.hasToggleShortcut
                            ? store.toggleShortcutLabel + " · 点击重新录制，按 Esc 取消，按 Delete 清空"
                            : "点击录制全局切换快捷键，按 Esc 取消",
                        onClick: {
                            store.toggleShortcutRecording()
                        }
                    )
                    .frame(width: 126, height: 32)

                    if store.hasToggleShortcut {
                        Button {
                            store.clearToggleShortcut()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空全局切换快捷键")
                        .help("清空快捷键并关闭屏幕键显示")
                    }
                }

                if store.permission != .granted {
                    HStack(spacing: 12) {
                        SettingsRowLabel(
                            title: "需要输入监控权限",
                            subtitle: store.permission == .denied
                                ? "当前未授权，请前往「通用」页允许 FocusKey 的输入监控权限"
                                : "尚未授权，请前往「通用」页添加并允许 FocusKey 的输入监控权限",
                            icon: "hand.raised",
                            iconTint: store.permission == .denied ? .orange : .secondary
                        )
                        Spacer(minLength: 12)
                        Button("前往通用设置") {
                            onOpenGeneralSettings()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("屏幕键显示")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• 快捷键：点击胶囊录制组合键（Esc 取消）；清空快捷键后将关闭并禁用屏幕键显示。")
                    Text("• 内存绘制：按键仅用于浮层展示，停留与淡出结束后立即清除。")
                    Text("• 自动暂停：安全输入、权限撤销或关闭显示时立即停止监听。")
                    if !store.shortcutMessage.isEmpty {
                        Text("• 状态：\(store.shortcutMessage)")
                    }
                }
            }

            Section {
                Picker("显示哪些按键", selection: Binding(get: { store.mode }, set: { store.setMode($0) })) {
                    ForEach(ScreenKeyDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Picker("可视化样式", selection: Binding(get: { store.visualizer }, set: { store.setVisualizer($0) })) {
                    ForEach(ScreenKeyVisualizer.allCases, id: \.self) { visualizer in
                        Text(visualizer.title).tag(visualizer)
                    }
                }

                Toggle("显示鼠标点击", isOn: Binding(get: { store.mouseClicks }, set: { store.setMouseClicks($0) }))
                    .toggleStyle(.switch)

                Toggle("显示浮层背景", isOn: Binding(get: { store.bezelEnabled }, set: { store.setBezelEnabled($0) }))
                    .toggleStyle(.switch)
            } header: {
                Text("显示内容与样式")
            }

            Section {
                HStack(spacing: 12) {
                    Text("字体大小")
                    Spacer(minLength: 12)
                    Slider(
                        value: Binding(get: { store.fontSize }, set: { store.setFontSize($0) }),
                        in: 20...72
                    )
                    .frame(width: 210)
                    .accessibilityLabel("浮层字体大小")
                    Text("\(Int(store.fontSize)) pt")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 46, alignment: .trailing)
                }

                ColorPicker(
                    "文字颜色",
                    selection: Binding(get: { store.textColor }, set: { store.setTextColor($0) }),
                    supportsOpacity: true
                )

                ColorPicker(
                    "背景颜色",
                    selection: Binding(get: { store.bezelColor }, set: { store.setBezelColor($0) }),
                    supportsOpacity: true
                )

                HStack(spacing: 12) {
                    Text("停留时间")
                    Spacer(minLength: 12)
                    Slider(
                        value: Binding(get: { store.linger }, set: { store.setLinger($0) }),
                        in: 0.2...3.0
                    )
                    .frame(width: 210)
                    .accessibilityLabel("按键停留时间")
                    Text(String(format: "%.1f 秒", store.linger))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 46, alignment: .trailing)
                }

                HStack(spacing: 12) {
                    Text("淡出时间")
                    Spacer(minLength: 12)
                    Slider(
                        value: Binding(get: { store.fade }, set: { store.setFade($0) }),
                        in: 0.1...2.0
                    )
                    .frame(width: 210)
                    .accessibilityLabel("按键淡出时间")
                    Text(String(format: "%.1f 秒", store.fade))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 46, alignment: .trailing)
                }
            } header: {
                Text("外观与动效")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { store.startPermissionPolling() }
        .onDisappear {
            store.stopRecordingToggleShortcut()
            store.stopPermissionPolling()
        }
    }
}
