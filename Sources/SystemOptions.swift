/**
 * [INPUT]: 辅助功能信任状态、SMAppService 登录项、GitHub 版本更新与发布者信任状态、键盘偏好与菜单栏进程反馈
 * [OUTPUT]: 开机启动、辅助功能、受限官方链接的软件更新行与四项键盘增强开关，异常或降级时提供安全手动入口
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
    private enum UpdateState {
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        case installing(String)
        case error(String)
    }

    private let privacy = NSButton()
    private let login = NSSwitch()
    private let approval = NSButton()
    private let updateButton = NSButton()
    private var status: NSTextField!
    private var updateStatus: NSTextField!
    private var lastTrusted: Bool?
    private var updateState: UpdateState = .idle
    private var activeTask: Task<Void, Never>?
    private var downloadTask: URLSessionDownloadTask?
    var parentPID: pid_t = 0
    var requiresVerifiedParent: Bool = false
    private let requestKey = "requestedAccessibility"
    private let loginY: CGFloat = 23
    private let privacyY: CGFloat = 69
    private let updateY: CGFloat = 115

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        cancelUpdate()
    }

    func configure() {
        for (name, symbol, y) in [
            ("开机启动", "power", loginY),
            ("辅助功能", "accessibility", privacyY),
            ("软件更新", "arrow.triangle.2.circlepath", updateY)
        ] {
            let image = NSImageView(frame: NSRect(x: 25, y: y - 9, width: 18, height: 18))
            image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image.contentTintColor = .secondaryLabelColor
            addSubview(image)
            _ = text(name, NSRect(x: 62, y: y - 9, width: 100, height: 20))
        }
        divider(46, inset: 62)
        divider(92, inset: 62)
        status = text("", .zero, size: 12, secondary: true)
        status.alignment = .right
        updateStatus = text("", NSRect(x: 166, y: updateY - 9, width: bounds.width - 288, height: 19), size: 12, secondary: true)
        updateStatus.alignment = .right
        updateStatus.lineBreakMode = .byTruncatingTail
        for button in [privacy, approval, updateButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            addSubview(button)
        }
        privacy.action = #selector(request)
        approval.title = "前往系统设置允许"
        approval.action = #selector(openLogin)
        approval.frame = NSRect(x: bounds.width - 209, y: loginY - 14, width: 140, height: 28)
        updateButton.action = #selector(updateAction)
        updateButton.frame = NSRect(x: bounds.width - 118, y: updateY - 14, width: 102, height: 28)
        login.controlSize = .small
        login.sizeToFit()
        login.setFrameOrigin(NSPoint(x: bounds.width - 39 - login.frame.width / 2, y: loginY - login.frame.height / 2))
        login.setAccessibilityLabel("开机启动")
        login.toolTip = "登录 Mac 后自动在菜单栏运行 FocusKey"
        login.target = self
        login.action = #selector(changeLogin)
        addSubview(login)
        if let cached = Updater.cachedRelease {
            updateState = .available(cached)
        }
        renderUpdateState()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(syncCachedUpdate),
            name: Updater.availableNotification, object: nil)
        styleCard()
    }

    @discardableResult
    func refresh() -> Bool {
        let trusted = AXIsProcessTrusted()
        let changed = lastTrusted != nil && lastTrusted != trusted
        lastTrusted = trusted
        let requested = UserDefaults.standard.bool(forKey: requestKey)
        privacy.isHidden = trusted
        privacy.title = requested ? "打开系统设置" : "请求权限"
        privacy.frame = NSRect(x: bounds.width - 118, y: privacyY - 14, width: 102, height: 28)
        status.frame = NSRect(x: 166, y: privacyY - 9, width: bounds.width - (trusted ? 188 : 288), height: 19)
        status.textColor = trusted ? .systemGreen : .secondaryLabelColor
        status.stringValue = trusted ? "已授权" : "未授权"
        let state = SMAppService.mainApp.status
        login.state = state == .enabled ? .on : .off
        approval.isHidden = state != .requiresApproval
        syncCachedUpdate()
        return changed
    }

    func cancelUpdate() {
        downloadTask?.cancel()
        downloadTask = nil
        activeTask?.cancel()
        activeTask = nil
    }

    func checkForUpdates(presentIfAvailable: Bool = true) {
        switch updateState {
        case .checking, .installing: return
        default: break
        }
        updateState = .checking
        renderUpdateState()
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await Updater.checkForUpdates()
                guard !Task.isCancelled else { return }
                switch outcome {
                case .upToDate:
                    self.updateState = .upToDate
                    self.renderUpdateState()
                case let .available(release):
                    self.updateState = .available(release)
                    self.renderUpdateState()
                    if presentIfAvailable {
                        self.presentUpdateSheet(release)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateState = .error(error.localizedDescription)
                self.renderUpdateState()
            }
        }
    }

    @objc private func syncCachedUpdate() {
        switch updateState {
        case .checking, .installing: return
        default: break
        }
        if let cached = Updater.cachedRelease {
            updateState = .available(cached)
        } else if case .available = updateState {
            updateState = .idle
        }
        renderUpdateState()
    }

    private func renderUpdateState() {
        updateStatus.toolTip = nil
        switch updateState {
        case .idle:
            updateStatus.textColor = .secondaryLabelColor
            updateStatus.stringValue = "当前 v\(AppVersion.current)"
            updateButton.title = "检查更新"
            updateButton.isEnabled = true
        case .checking:
            updateStatus.textColor = .secondaryLabelColor
            updateStatus.stringValue = "正在检查…"
            updateButton.title = "检查中…"
            updateButton.isEnabled = false
        case .upToDate:
            updateStatus.textColor = .secondaryLabelColor
            updateStatus.stringValue = "已是最新 v\(AppVersion.current)"
            updateButton.title = "检查更新"
            updateButton.isEnabled = true
        case let .available(release):
            updateStatus.textColor = .controlAccentColor
            updateStatus.stringValue = "发现新版本 v\(release.version)"
            updateButton.title = "查看更新"
            updateButton.isEnabled = true
        case let .installing(text):
            updateStatus.textColor = .secondaryLabelColor
            updateStatus.stringValue = text
            updateStatus.toolTip = text
            updateButton.title = downloadTask != nil ? "取消" : "更新中…"
            updateButton.isEnabled = downloadTask != nil
        case let .error(message):
            updateStatus.textColor = .systemOrange
            updateStatus.stringValue = message
            updateStatus.toolTip = message
            updateButton.title = "重试"
            updateButton.isEnabled = true
        }
    }

    @objc private func updateAction() {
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

    private func presentUpdateSheet(_ release: UpdateRelease) {
        guard let window else { return }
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
            renderUpdateState()
        }
    }

    private func startInstall(_ release: UpdateRelease) {
        updateState = .installing("正在准备下载…")
        renderUpdateState()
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
                        guard let self else { return }
                        self.updateState = .installing(text)
                        self.renderUpdateState()
                    },
                    onTask: { [weak self] task in
                        guard let self else { return }
                        self.downloadTask = task
                        self.renderUpdateState()
                    },
                    onHelperExitedEarly: { [weak self] status, detail in
                        guard let self else { return }
                        helperExitedEarly = true
                        let message = detail ?? "更新替换进程异常退出（状态码 \(status)），原版本未受影响"
                        self.downloadTask = nil
                        self.updateState = .error(message)
                        self.renderUpdateState()
                        if let window = self.window {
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
                switch outcome {
                case .restarting:
                    if !helperExitedEarly {
                        self.updateState = .installing("正在重启以完成更新…")
                        self.renderUpdateState()
                    }
                case let .savedDMG(url, opened):
                    self.updateState = .available(release)
                    self.renderUpdateState()
                    if let window = self.window {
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
                    self.renderUpdateState()
                    if let window = self.window {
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
                self.updateState = .available(release)
                self.renderUpdateState()
            } catch let updateError as UpdateError where updateError.shouldOfferManualDownload {
                self.downloadTask = nil
                self.updateState = .error(updateError.localizedDescription)
                self.renderUpdateState()
                if let window = self.window {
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
                self.updateState = .error(error.localizedDescription)
                self.renderUpdateState()
            }
        }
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
