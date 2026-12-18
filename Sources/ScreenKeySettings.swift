/**
 * [INPUT]: ScreenKeyPreferences、Input Monitoring 状态、DistributedNotificationCenter 偏好变化通知、onOpenGeneralSettings 导航回调与 SwiftUI 原生控件
 * [OUTPUT]: 原生 macOS Grouped Form 版本的 ScreenKeySettingsFormView 与 ScreenKeySettingsStore（无独立开/关开关，提供单行可清空键帽快捷键、样式与显示设置及未授权前往通用页引导）
 * [POS]: 直接读写 ScreenKeyPreferences 且不在按键显示页发起权限请求（通用页为设置界面中输入监控唯一手动管理入口；菜单栏开启 toggle() 在未授权时仍可触发系统请求）；1 秒权限轮询仅在页面可见期（onAppear/onDisappear）启停，DistributedNotificationCenter 观察者（changed/statusChanged，跨进程实际由 changed 送达，ScreenKeyDisplay.publishStatus() 的 statusChanged 为本地 NotificationCenter.default 不跨进程）自 Store init 持续至 deinit（由 SettingsController 持有）
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import SwiftUI

final class ScreenKeySettingsStore: ObservableObject {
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
    @Published var syncError = ""
    @Published var permission: ScreenKeyPermission = .unknown
    @Published var secureInputEnabled = false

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
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshPermission()
        }
        timer.tolerance = 0.3
        permissionTimer = timer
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
        let committed = ScreenKeyPreferences.setEnabled(value, requestPermission: false)
        let state = ScreenKeyPreferences.authoritativeState()
        enabled = value ? (committed && state.enabled) : state.enabled
        if committed {
            shortcutError = ""
            syncError = ""
        } else {
            shortcutError = value
                ? "启用失败：偏好同步或与后台通信失败，已保持关闭"
                : "关闭未确认：偏好同步或与后台通信失败，后台已触发安全停用"
        }
        refreshPermission()
    }

    func setMode(_ value: ScreenKeyDisplayMode) {
        if ScreenKeyPreferences.set(value.rawValue, for: "mode") {
            mode = value
            syncError = ""
        } else {
            syncError = "显示范围未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setVisualizer(_ value: ScreenKeyVisualizer) {
        if ScreenKeyPreferences.set(value.rawValue, for: "visualizer") {
            visualizer = value
            syncError = ""
        } else {
            syncError = "可视化样式未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setFontSize(_ value: Double) {
        if ScreenKeyPreferences.set(value, for: "fontSize") {
            fontSize = value
            syncError = ""
        } else {
            syncError = "字体大小未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setMouseClicks(_ value: Bool) {
        if ScreenKeyPreferences.set(value, for: "mouseClicks") {
            mouseClicks = value
            syncError = ""
        } else {
            syncError = "鼠标点击设置未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setBezelEnabled(_ value: Bool) {
        if ScreenKeyPreferences.set(value, for: "bezelEnabled") {
            bezelEnabled = value
            syncError = ""
        } else {
            syncError = "浮层背景设置未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setTextColor(_ color: Color) {
        if ScreenKeyPreferences.saveColor(NSColor(color), for: "textColor") {
            textColor = color
            syncError = ""
        } else {
            syncError = "文字颜色未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setBezelColor(_ color: Color) {
        if ScreenKeyPreferences.saveColor(NSColor(color), for: "bezelColor") {
            bezelColor = color
            syncError = ""
        } else {
            syncError = "背景颜色未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setLinger(_ value: Double) {
        if ScreenKeyPreferences.set(value, for: "linger") {
            linger = value
            syncError = ""
        } else {
            syncError = "停留时间未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setFade(_ value: Double) {
        if ScreenKeyPreferences.set(value, for: "fade") {
            fade = value
            syncError = ""
        } else {
            syncError = "淡出时间未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func setToggleShortcut(key: UInt32, modifiers: UInt32) {
        if ScreenKeyPreferences.saveToggleShortcut(key: key, modifiers: modifiers) {
            toggleKey = key
            toggleModifiers = modifiers
            shortcutError = ""
            syncError = ""
        } else {
            shortcutError = "快捷键未确认：偏好同步或与后台通信失败"
            refresh()
        }
    }

    func clearToggleShortcut() {
        stopRecordingToggleShortcut()
        let committed = ScreenKeyPreferences.clearToggleShortcut()
        let state = ScreenKeyPreferences.authoritativeState()
        let shortcut = ScreenKeyPreferences.toggleShortcut()
        toggleKey = shortcut?.key
        toggleModifiers = shortcut?.modifiers
        enabled = state.enabled
        if committed {
            shortcutError = ""
            syncError = ""
        } else {
            shortcutError = "关闭未确认：偏好同步或与后台通信失败，后台已触发安全停用"
        }
        refreshPermission()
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

                if !store.syncError.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(store.syncError)
                            .font(.caption)
                            .foregroundStyle(.orange)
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
