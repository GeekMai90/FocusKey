/**
 * [INPUT]: 辅助功能信任状态、Input Monitoring 状态、SMAppService 登录项、GitHub 版本更新与发布者信任状态、键盘偏好与菜单栏进程反馈
 * [OUTPUT]: SystemOptionsStore 共享状态桥接与通用页/键盘增强页原生 Grouped Form 视图，异常或降级时提供安全手动入口
 * [POS]: 单一事实来源读取并回写系统权限、开机启动、软件更新与键盘增强偏好，不复制偏好状态
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import ServiceManagement
import SwiftUI

final class SystemOptionsStore: ObservableObject {
    enum UpdateState {
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        case installing(String)
        case error(String)
    }

    @Published var loginEnabled = false
    @Published var loginRequiresApproval = false
    @Published var accessibilityTrusted = false
    @Published var accessibilityRequested = false
    @Published var inputPermission: ScreenKeyPermission = .unknown
    @Published var secureInputEnabled = false
    @Published var updateState: UpdateState = .idle
    @Published var canCancelDownload = false

    @Published var hyperEnabled = false
    @Published var escapeEnabled = false
    @Published var mehEnabled = false
    @Published var navigationEnabled = false
    @Published var keyboardError = ""

    weak var hostWindow: NSWindow?
    var parentPID: pid_t = 0
    var requiresVerifiedParent: Bool = false

    private let requestKey = "requestedAccessibility"
    private var lastTrusted: Bool?
    private var keyboardInitialized = false
    private var activeTask: Task<Void, Never>?
    private var downloadTask: URLSessionDownloadTask?

    init(parentPID: pid_t = 0, requiresVerifiedParent: Bool = false) {
        self.parentPID = parentPID
        self.requiresVerifiedParent = requiresVerifiedParent
        if let cached = Updater.cachedRelease {
            updateState = .available(cached)
        }
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(syncCachedUpdate),
            name: Updater.availableNotification, object: nil)
        center.addObserver(self, selector: #selector(syncInputMonitoring),
            name: ScreenKeyPreferences.changed, object: nil)
        center.addObserver(self, selector: #selector(syncInputMonitoring),
            name: ScreenKeyPreferences.statusChanged, object: nil)
        center.addObserver(self, selector: #selector(receiveKeyboardStatus(_:)),
            name: KeyFeature.status, object: nil)
        refresh(notifyKeyboard: false)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        cancelUpdate()
    }

    @discardableResult
    func refresh(notifyKeyboard: Bool = false) -> Bool {
        let trusted = AXIsProcessTrusted()
        let changed = lastTrusted != nil && lastTrusted != trusted
        lastTrusted = trusted
        accessibilityTrusted = trusted
        accessibilityRequested = UserDefaults.standard.bool(forKey: requestKey)

        let state = SMAppService.mainApp.status
        loginEnabled = state == .enabled
        loginRequiresApproval = state == .requiresApproval

        syncInputMonitoring()
        syncCachedUpdate()
        refreshKeyboard(notify: notifyKeyboard || changed)
        return changed
    }

    func refreshKeyboard(notify: Bool = false) {
        hyperEnabled = KeyFeature.hyper.enabled
        escapeEnabled = hyperEnabled && KeyFeature.escape.enabled
        mehEnabled = KeyFeature.meh.enabled
        navigationEnabled = KeyFeature.navigation.enabled

        if notify || !keyboardInitialized || !keyboardError.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(KeyFeature.changed, object: nil,
                userInfo: nil, deliverImmediately: true)
        }
    }

    func setKeyFeature(_ feature: KeyFeature, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "keyboard." + feature.rawValue)
        refreshKeyboard(notify: true)
    }

    func retryKeyboardRefresh() {
        refreshKeyboard(notify: true)
    }

    @objc private func receiveKeyboardStatus(_ note: Notification) {
        let message = note.object as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.keyboardInitialized = true
            self.keyboardError = message
        }
    }

    @objc func syncInputMonitoring() {
        let permission = ScreenKeyPermission.current
        let secure = IsSecureEventInputEnabled()
        if Thread.isMainThread {
            inputPermission = permission
            secureInputEnabled = secure
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.inputPermission = permission
                self?.secureInputEnabled = secure
            }
        }
    }

    // MARK: - Login & Permissions

    func setLoginEnabled(_ enabled: Bool) {
        defer { _ = refresh(notifyKeyboard: false) }
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .requiresApproval {
                    openLoginItems()
                } else if service.status != .enabled {
                    try service.register()
                }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法更改开机启动设置"
            if let window = hostWindow {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func requestAccessibility() {
        if !UserDefaults.standard.bool(forKey: requestKey) {
            UserDefaults.standard.set(true, forKey: requestKey)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        _ = refresh(notifyKeyboard: false)
    }

    func requestInputMonitoring() {
        if ScreenKeyPermission.current != .unknown {
            ScreenKeyPermission.openSettings()
        } else {
            ScreenKeyPermission.request()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.syncInputMonitoring()
                if ScreenKeyPermission.current != .granted {
                    ScreenKeyPermission.openSettings()
                }
            }
        }
    }

    // MARK: - Software Updates

    var updateStatusText: String {
        switch updateState {
        case .idle: return "当前 v\(AppVersion.current)"
        case .checking: return "正在检查…"
        case .upToDate: return "已是最新 v\(AppVersion.current)"
        case let .available(release): return "发现新版本 v\(release.version)"
        case let .installing(text): return text
        case let .error(message): return message
        }
    }

    var updateStatusColor: Color {
        switch updateState {
        case .available: return .accentColor
        case .error: return .orange
        default: return .secondary
        }
    }

    var updateButtonTitle: String {
        switch updateState {
        case .idle, .upToDate: return "检查更新"
        case .checking: return "检查中…"
        case .available: return "查看更新"
        case .installing: return canCancelDownload ? "取消" : "更新中…"
        case .error: return "重试"
        }
    }

    var updateButtonEnabled: Bool {
        switch updateState {
        case .checking: return false
        case .installing: return canCancelDownload
        default: return true
        }
    }

    var isUpdateAvailable: Bool {
        if case .available = updateState { return true }
        return false
    }

    func cancelUpdate() {
        downloadTask?.cancel()
        downloadTask = nil
        canCancelDownload = false
        activeTask?.cancel()
        activeTask = nil
    }

    func performUpdateAction() {
        switch updateState {
        case .installing:
            downloadTask?.cancel()
        case let .available(release):
            presentUpdateSheet(release)
        case .idle, .upToDate, .error:
            checkForUpdates(presentIfAvailable: true)
        case .checking:
            break
        }
    }

    func checkForUpdates(presentIfAvailable: Bool = true) {
        switch updateState {
        case .checking, .installing: return
        default: break
        }
        updateState = .checking
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await Updater.checkForUpdates()
                guard !Task.isCancelled else { return }
                switch outcome {
                case .upToDate:
                    self.updateState = .upToDate
                case let .available(release):
                    self.updateState = .available(release)
                    if presentIfAvailable {
                        self.presentUpdateSheet(release)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateState = .error(error.localizedDescription)
            }
        }
    }

    @objc private func syncCachedUpdate() {
        let apply = { [weak self] in
            guard let self else { return }
            switch self.updateState {
            case .checking, .installing: return
            default: break
            }
            if let cached = Updater.cachedRelease {
                self.updateState = .available(cached)
            } else if case .available = self.updateState {
                self.updateState = .idle
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func presentUpdateSheet(_ release: UpdateRelease) {
        guard let window = hostWindow else { return }
        let alert = NSAlert()
        alert.messageText = "发现新版本 FocusKey v\(release.version)"
        var details = ["当前版本 v\(AppVersion.current)"]
        if release.assetSize > 0 {
            details.append("安装包 \(ByteCountFormatter.string(fromByteCount: release.assetSize, countStyle: .file))")
        }
        let capability = Updater.installCapability(
            for: release,
            parentPID: parentPID,
            requiresVerifiedParent: requiresVerifiedParent
        )
        let releasePageURL = Updater.safeReleasePageURL(release.htmlURL)
        var info = details.joined(separator: " · ")
        switch capability {
        case .manualWebPage:
            if !Updater.hasPublisherTrustAnchor() {
                info += "\n当前版本未绑定受信任的自动更新发布者签名，为保障安全请前往 GitHub 官方发布页手动下载。"
            } else if release.assetURL == nil {
                info += "\n该版本未提供适用于当前架构的 DMG 安装包，请前往 GitHub 官方发布页查看。"
            } else if release.sha256 == nil {
                info += "\n安装包缺少 SHA-256 校验信息，请前往 GitHub 官方发布页手动下载。"
            } else {
                info += "\n该版本无法完成自动签名校验，请前往 GitHub 官方发布页手动下载。"
            }
        case .downloadPackageOnly:
            info += "\n当前运行环境不支持原地替换，下载并校验完成后请手动拖入「应用程序」。"
        case .autoInstallInPlace:
            if AXIsProcessTrusted() {
                info += "\n更新后如自动聚焦或键盘增强未生效，请在系统设置中重新勾选辅助功能。"
            }
        }
        alert.informativeText = info

        let trimmedNotes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 150))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let textView = NSTextView(frame: scroll.bounds)
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.font = .systemFont(ofSize: 12)
            textView.textColor = .labelColor
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.string = trimmedNotes
            textView.autoresizingMask = [.width]
            scroll.documentView = textView
            alert.accessoryView = scroll
        }

        switch capability {
        case .autoInstallInPlace:
            alert.addButton(withTitle: "下载并安装")
            alert.addButton(withTitle: "在 GitHub 查看")
            alert.addButton(withTitle: "稍后").keyEquivalent = "\u{1b}"
        case .downloadPackageOnly:
            alert.addButton(withTitle: "下载安装包")
            alert.addButton(withTitle: "在 GitHub 查看")
            alert.addButton(withTitle: "稍后").keyEquivalent = "\u{1b}"
        case .manualWebPage:
            alert.addButton(withTitle: "前往 GitHub 下载")
            alert.addButton(withTitle: "稍后").keyEquivalent = "\u{1b}"
        }

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch capability {
            case .autoInstallInPlace, .downloadPackageOnly:
                if response == .alertFirstButtonReturn {
                    self.startInstall(release)
                } else if response == .alertSecondButtonReturn {
                    self.openOfficialReleasePage(releasePageURL)
                }
            case .manualWebPage:
                if response == .alertFirstButtonReturn {
                    self.openOfficialReleasePage(releasePageURL)
                }
            }
        }
    }

    private func openOfficialReleasePage(_ url: URL) {
        let safeURL = Updater.safeReleasePageURL(url)
        if !NSWorkspace.shared.open(safeURL) {
            updateState = .error("无法打开浏览器，请手动访问 \(safeURL.absoluteString)")
        }
    }

    private func startInstall(_ release: UpdateRelease) {
        updateState = .installing("正在准备下载…")
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var helperExitedEarly = false
            do {
                let outcome = try await Updater.downloadAndInstall(
                    release,
                    parentPID: self.parentPID,
                    requiresVerifiedParent: self.requiresVerifiedParent,
                    onStatus: { [weak self] text in
                        self?.updateState = .installing(text)
                    },
                    onTask: { [weak self] task in
                        self?.downloadTask = task
                        self?.canCancelDownload = task != nil
                    },
                    onHelperExitedEarly: { [weak self] status, detail in
                        guard let self else { return }
                        helperExitedEarly = true
                        let message = detail ?? "更新替换进程异常退出（状态码 \(status)），原版本未受影响"
                        self.downloadTask = nil
                        self.canCancelDownload = false
                        self.updateState = .error(message)
                        if let window = self.hostWindow {
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = "自动更新未完成"
                            alert.informativeText = message
                            alert.addButton(withTitle: "前往 GitHub 下载")
                            alert.addButton(withTitle: "好").keyEquivalent = "\u{1b}"
                            alert.beginSheetModal(for: window) { [weak self] resp in
                                if resp == .alertFirstButtonReturn {
                                    self?.openOfficialReleasePage(release.htmlURL)
                                }
                            }
                        }
                    }
                )
                self.downloadTask = nil
                self.canCancelDownload = false
                switch outcome {
                case .restarting:
                    if !helperExitedEarly {
                        self.updateState = .installing("正在重启以完成更新…")
                    }
                case let .savedDMG(url, opened):
                    self.updateState = .available(release)
                    if let window = self.hostWindow {
                        let alert = NSAlert()
                        if opened {
                            alert.messageText = "请手动拖入「应用程序」完成更新"
                            alert.informativeText = "当前运行环境无法直接原地替换。已下载并验证 \(url.lastPathComponent) 并为你打开，请将 FocusKey 拖入「应用程序」替换。"
                            alert.addButton(withTitle: "好")
                            _ = await alert.beginSheetModal(for: window)
                        } else {
                            alert.messageText = "安装包已保存，但未能自动打开"
                            alert.informativeText = "已验证并安全保存到：\n\(url.path)\n请手动双击打开并将 FocusKey 拖入「应用程序」替换。"
                            alert.addButton(withTitle: "在访达中显示")
                            alert.addButton(withTitle: "好").keyEquivalent = "\u{1b}"
                            let resp = await alert.beginSheetModal(for: window)
                            if resp == .alertFirstButtonReturn {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }
                case let .savedVerifiedApp(appURL):
                    self.updateState = .available(release)
                    if let window = self.hostWindow {
                        let alert = NSAlert()
                        alert.messageText = "已验证新版本应用，请手动拖入「应用程序」"
                        alert.informativeText = "已验证并安全保存 FocusKey.app 至：\n\(appURL.path)\n请将其拖入「应用程序」完成替换。"
                        alert.addButton(withTitle: "在访达中显示")
                        alert.addButton(withTitle: "好").keyEquivalent = "\u{1b}"
                        let resp = await alert.beginSheetModal(for: window)
                        if resp == .alertFirstButtonReturn {
                            NSWorkspace.shared.activateFileViewerSelecting([appURL])
                        }
                    }
                }
            } catch UpdateError.cancelled {
                self.downloadTask = nil
                self.canCancelDownload = false
                self.updateState = .available(release)
            } catch let updateError as UpdateError where updateError.shouldOfferManualDownload {
                self.downloadTask = nil
                self.canCancelDownload = false
                self.updateState = .error(updateError.localizedDescription)
                if let window = self.hostWindow {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "无法自动安装更新"
                    alert.informativeText = updateError.localizedDescription
                    alert.addButton(withTitle: "前往 GitHub 下载")
                    alert.addButton(withTitle: "好").keyEquivalent = "\u{1b}"
                    let resp = await alert.beginSheetModal(for: window)
                    if resp == .alertFirstButtonReturn {
                        self.openOfficialReleasePage(release.htmlURL)
                    }
                }
            } catch {
                self.downloadTask = nil
                self.canCancelDownload = false
                self.updateState = .error(error.localizedDescription)
            }
        }
    }
}

// MARK: - 通用设置页（原生 Grouped Form）

struct GeneralSettingsPage: View {
    @ObservedObject var store: SystemOptionsStore

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { store.loginEnabled },
            set: { store.setLoginEnabled($0) }
        )
    }

    private var inputStatusLabel: (text: String, color: Color) {
        if store.secureInputEnabled {
            return ("安全输入暂停", .orange)
        }
        switch store.inputPermission {
        case .granted: return ("已授权", .green)
        case .denied: return ("未授权", .orange)
        case .unknown: return ("尚未决定", .secondary)
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: "开机启动",
                        subtitle: "登录 Mac 后自动在菜单栏运行 FocusKey",
                        icon: "power"
                    )
                    Spacer(minLength: 12)
                    if store.loginRequiresApproval {
                        Button("前往系统设置允许") {
                            store.openLoginItems()
                        }
                        .controlSize(.small)
                    }
                    Toggle("", isOn: loginBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel("开机启动")
                }

                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: "软件更新",
                        subtitle: nil,
                        icon: "arrow.triangle.2.circlepath"
                    )
                    Spacer(minLength: 12)
                    Text(store.updateStatusText)
                        .font(.callout)
                        .foregroundStyle(store.updateStatusColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(store.updateStatusText)
                    if store.isUpdateAvailable {
                        Button(store.updateButtonTitle) {
                            store.performUpdateAction()
                        }
                        .controlSize(.small)
                        .disabled(!store.updateButtonEnabled)
                        .adaptiveGlassButton(prominent: true)
                    } else {
                        Button(store.updateButtonTitle) {
                            store.performUpdateAction()
                        }
                        .controlSize(.small)
                        .disabled(!store.updateButtonEnabled)
                    }
                }
            } header: {
                Text("启动与更新")
            }

            Section {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: "辅助功能",
                        subtitle: "用于自动聚焦输入框与键盘增强",
                        icon: "accessibility"
                    )
                    Spacer(minLength: 12)
                    StatusBadgeView(
                        text: store.accessibilityTrusted ? "已授权" : "未授权",
                        color: store.accessibilityTrusted ? .green : .secondary
                    )
                    if !store.accessibilityTrusted {
                        Button(store.accessibilityRequested ? "打开系统设置" : "请求权限") {
                            store.requestAccessibility()
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: "输入监控",
                        subtitle: "仅开启「按键显示」时用于屏幕浮层，不记录输入",
                        icon: "hand.raised"
                    )
                    Spacer(minLength: 12)
                    let badge = inputStatusLabel
                    StatusBadgeView(text: badge.text, color: badge.color)
                        .help(store.secureInputEnabled ? "当前处于 macOS 安全输入状态，已暂停按键监听并清空浮层" : "")
                    Button(store.inputPermission == .unknown ? "请求权限" : "打开系统设置") {
                        store.requestInputMonitoring()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("系统权限")
            } footer: {
                Text("辅助功能用于 ChatGPT、豆包与微信的输入框聚焦及 Hyper / Meh / Vim 键盘增强。输入监控默认关闭，仅在你主动开启「按键显示」并授权后于内存短暂显示按键，停留与淡出结束后立即清除，绝不写入日志或文件。更改系统设置后返回此窗口即可自动同步状态。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - 键盘增强页（原生 Grouped Form）

struct KeyboardSettingsPage: View {
    @ObservedObject var store: SystemOptionsStore

    private func binding(for feature: KeyFeature, get: @escaping () -> Bool) -> Binding<Bool> {
        Binding(
            get: get,
            set: { store.setKeyFeature(feature, enabled: $0) }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: binding(for: .hyper, get: { store.hyperEnabled })) {
                    SettingsRowLabel(
                        title: "Caps Lock 作为 Hyper",
                        subtitle: "按住配合其他键发送 ⌃⌥⇧⌘，同时占用实体菜单键"
                    )
                }
                .toggleStyle(.switch)

                Toggle(isOn: binding(for: .escape, get: { store.escapeEnabled })) {
                    SettingsRowLabel(
                        title: "轻按 Caps Lock 发送 Esc",
                        subtitle: "单独按下并在 1 秒内松开"
                    )
                }
                .toggleStyle(.switch)
                .disabled(!store.hyperEnabled)

                Toggle(isOn: binding(for: .meh, get: { store.mehEnabled })) {
                    SettingsRowLabel(
                        title: "右 Option 作为 Meh",
                        subtitle: "按住配合其他键发送 ⌃⌥⇧"
                    )
                }
                .toggleStyle(.switch)

                Toggle(isOn: binding(for: .navigation, get: { store.navigationEnabled })) {
                    SettingsRowLabel(
                        title: "Vim 方向键",
                        subtitle: "Hyper + H J K L 对应 ← ↓ ↑ →，Hyper + 分号对应 ⌘→"
                    )
                }
                .toggleStyle(.switch)
            } header: {
                Text("按键映射与导航")
            } footer: {
                Text("键盘增强仅在启用对应开关且实体按键触发时工作，不会读取或记录输入内容；停用后自动撤销临时 Caps Lock 映射。")
            }

            if !store.keyboardError.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(store.keyboardError)
                            .font(.callout)
                            .foregroundStyle(.orange)
                        Spacer(minLength: 12)
                        Button("刷新") {
                            store.retryKeyboardRefresh()
                        }
                        .controlSize(.small)
                    }
                } header: {
                    Text("运行状态")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
