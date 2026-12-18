/**
 * [INPUT]: 辅助功能信任状态、Input Monitoring 状态、SMAppService 登录项、GitHub 版本更新与发布者信任状态、键盘偏好与菜单栏进程反馈
 * [OUTPUT]: 通用页分组卡片（开机启动、软件更新、辅助功能与输入监控状态及说明）与键盘增强四项开关，异常或降级时提供安全手动入口
 * [POS]: 供 SettingsController 在通用与键盘增强分区中按 preferredHeight 嵌入，进入页面、窗口激活或收到状态通知时回读状态
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import ServiceManagement

final class KeyboardOptions: TopDownView {
    private(set) var preferredHeight: CGFloat = 296
    private let status = NSTextField(labelWithString: "")
    private lazy var retry = NSButton(title: "刷新", target: self, action: #selector(retryRefresh))
    private var switches = [KeyFeature: NSSwitch]()
    private var initialized = false
    private var hasError = false

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func configure() {
        let groupTitle = makeSectionGroupLabel("按键映射与导航", y: 0, width: bounds.width)
        addSubview(groupTitle)

        let entries: [(KeyFeature, String, String)] = [
            (.hyper, "Caps Lock 作为 Hyper", "按住配合其他键发送 ⌃⌥⇧⌘，同时占用实体菜单键"),
            (.escape, "轻按 Caps Lock 发送 Esc", "单独按下并在 1 秒内松开"),
            (.meh, "右 Option 作为 Meh", "按住配合其他键发送 ⌃⌥⇧"),
            (.navigation, "Vim 方向键", "Hyper + H J K L 对应 ← ↓ ↑ →，Hyper + 分号对应 ⌘→")
        ]
        let rowHeight: CGFloat = 56
        let card = SettingsSurface(frame: NSRect(x: 0, y: 26, width: bounds.width, height: CGFloat(entries.count) * rowHeight))
        for (index, entry) in entries.enumerated() {
            let y = CGFloat(index) * rowHeight
            if index > 0 { card.divider(y, inset: 16) }
            _ = card.text(entry.1, NSRect(x: 16, y: y + 8, width: bounds.width - 96, height: 20))
            _ = card.text(entry.2, NSRect(x: 16, y: y + 30, width: bounds.width - 96, height: 18), size: 11, weight: .regular, secondary: true)
            let control = NSSwitch()
            control.controlSize = .small
            control.sizeToFit()
            control.setFrameOrigin(NSPoint(x: bounds.width - 16 - control.frame.width, y: y + (rowHeight - control.frame.height) / 2))
            control.setAccessibilityLabel(entry.1)
            control.target = self
            control.action = #selector(change(_:))
            switches[entry.0] = control
            card.addSubview(control)
        }
        card.styleCard()
        addSubview(card)

        status.frame = NSRect(x: 2, y: card.frame.maxY + 12, width: bounds.width - 68, height: 20)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        addSubview(status)
        retry.isHidden = true
        retry.bezelStyle = .rounded
        retry.controlSize = .small
        retry.frame = NSRect(x: bounds.width - 60, y: card.frame.maxY + 8, width: 60, height: 26)
        addSubview(retry)

        preferredHeight = retry.frame.maxY + 6
        frame.size.height = preferredHeight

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

final class SystemOptions: TopDownView {
    private enum UpdateState {
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        case installing(String)
        case error(String)
    }

    private(set) var preferredHeight: CGFloat = 400
    private let privacy = NSButton()
    private let inputPrivacy = NSButton()
    private let login = NSSwitch()
    private let approval = NSButton()
    private let updateButton = NSButton()
    private var status: NSTextField!
    private var inputStatus: NSTextField!
    private var updateStatus: NSTextField!
    private var lastTrusted: Bool?
    private var updateState: UpdateState = .idle
    private var activeTask: Task<Void, Never>?
    private var downloadTask: URLSessionDownloadTask?
    var parentPID: pid_t = 0
    var requiresVerifiedParent: Bool = false
    private let requestKey = "requestedAccessibility"

    private let systemRowHeight: CGFloat = 48
    private let permissionRowHeight: CGFloat = 62

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        cancelUpdate()
    }

    func configure() {
        let width = bounds.width
        let rightEdge = width - 16

        // --- 分组 1：启动与更新 ---
        addSubview(makeSectionGroupLabel("启动与更新", y: 0, width: width))
        let systemCard = SettingsSurface(frame: NSRect(x: 0, y: 26, width: width, height: systemRowHeight * 2))
        let loginCenterY = systemRowHeight / 2
        let updateCenterY = systemRowHeight + systemRowHeight / 2

        addRowIcon("power", in: systemCard, centerY: loginCenterY)
        _ = systemCard.text("开机启动", NSRect(x: 48, y: loginCenterY - 10, width: 120, height: 20))
        systemCard.divider(systemRowHeight, inset: 48)

        addRowIcon("arrow.triangle.2.circlepath", in: systemCard, centerY: updateCenterY)
        _ = systemCard.text("软件更新", NSRect(x: 48, y: updateCenterY - 10, width: 96, height: 20))

        updateStatus = systemCard.text("", NSRect(x: 146, y: updateCenterY - 9, width: rightEdge - 114 - 146, height: 19), size: 12, weight: .regular, secondary: true)
        updateStatus.alignment = .right
        updateStatus.lineBreakMode = .byTruncatingTail

        login.controlSize = .small
        login.sizeToFit()
        login.setFrameOrigin(NSPoint(x: rightEdge - login.frame.width, y: loginCenterY - login.frame.height / 2))
        login.setAccessibilityLabel("开机启动")
        login.toolTip = "登录 Mac 后自动在菜单栏运行 FocusKey"
        login.target = self
        login.action = #selector(changeLogin)
        systemCard.addSubview(login)

        configureButton(approval, title: "前往系统设置允许", action: #selector(openLogin), in: systemCard)
        approval.frame = NSRect(x: login.frame.minX - 150, y: loginCenterY - 14, width: 140, height: 28)

        configureButton(updateButton, title: "检查更新", action: #selector(updateAction), in: systemCard)
        updateButton.frame = NSRect(x: rightEdge - 102, y: updateCenterY - 14, width: 102, height: 28)

        systemCard.styleCard()
        addSubview(systemCard)

        // --- 分组 2：系统权限 ---
        let permissionLabelY = systemCard.frame.maxY + 18
        addSubview(makeSectionGroupLabel("系统权限", y: permissionLabelY, width: width))
        let permissionCard = SettingsSurface(frame: NSRect(x: 0, y: permissionLabelY + 24, width: width, height: permissionRowHeight * 2))
        let axCenterY = permissionRowHeight / 2
        let inputCenterY = permissionRowHeight + permissionRowHeight / 2

        addRowIcon("accessibility", in: permissionCard, centerY: axCenterY)
        _ = permissionCard.text("辅助功能", NSRect(x: 48, y: 12, width: 120, height: 20))
        let axSubtitle = permissionCard.text("用于自动聚焦输入框与键盘增强", NSRect(x: 48, y: 33, width: 224, height: 17), size: 11, weight: .regular, secondary: true)
        axSubtitle.lineBreakMode = .byTruncatingTail
        permissionCard.divider(permissionRowHeight, inset: 48)

        addRowIcon("hand.raised", in: permissionCard, centerY: inputCenterY)
        _ = permissionCard.text("输入监控", NSRect(x: 48, y: permissionRowHeight + 12, width: 120, height: 20))
        let inputSubtitle = permissionCard.text("仅开启按键显示时用于浮层展示", NSRect(x: 48, y: permissionRowHeight + 33, width: 224, height: 17), size: 11, weight: .regular, secondary: true)
        inputSubtitle.lineBreakMode = .byTruncatingTail

        status = permissionCard.text("", .zero, size: 12, weight: .medium, secondary: true)
        status.alignment = .right
        configureButton(privacy, title: "请求权限", action: #selector(request), in: permissionCard)
        privacy.frame = NSRect(x: rightEdge - 102, y: axCenterY - 14, width: 102, height: 28)

        inputStatus = permissionCard.text("", NSRect(x: 278, y: inputCenterY - 9, width: rightEdge - 110 - 278, height: 19), size: 12, weight: .medium, secondary: true)
        inputStatus.alignment = .right
        inputStatus.lineBreakMode = .byTruncatingTail
        configureButton(inputPrivacy, title: "打开系统设置", action: #selector(requestInputMonitoring), in: permissionCard)
        inputPrivacy.frame = NSRect(x: rightEdge - 102, y: inputCenterY - 14, width: 102, height: 28)

        permissionCard.styleCard()
        addSubview(permissionCard)

        // --- 分组 3：权限说明与隐私边界 ---
        let guidanceLabelY = permissionCard.frame.maxY + 18
        addSubview(makeSectionGroupLabel("权限与隐私说明", y: guidanceLabelY, width: width))
        let guidanceText = [
            "• 辅助功能：用于 ChatGPT、豆包与微信的输入框聚焦及 Hyper / Meh / Vim 键盘增强。",
            "• 输入监控：默认关闭；仅在你主动开启「按键显示」并授权后临时监听，停留与淡出结束后立即清除，绝不写入日志或文件。",
            "• 在系统设置更改权限后返回本窗口会自动刷新状态；应用更新后若权限未生效，可在系统设置中重新勾选 FocusKey。"
        ].joined(separator: "\n")
        let guidanceField = NSTextField(wrappingLabelWithString: guidanceText)
        guidanceField.font = .systemFont(ofSize: 11.5)
        guidanceField.textColor = .secondaryLabelColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        guidanceField.attributedStringValue = NSAttributedString(
            string: guidanceText,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]
        )
        let textWidth = width - 32
        guidanceField.preferredMaxLayoutWidth = textWidth
        let measured = guidanceField.sizeThatFits(NSSize(width: textWidth, height: 400))
        let guidanceCardHeight = ceil(measured.height) + 22
        let guidanceCard = SettingsSurface(frame: NSRect(x: 0, y: guidanceLabelY + 24, width: width, height: guidanceCardHeight))
        guidanceField.frame = NSRect(x: 16, y: 11, width: textWidth, height: ceil(measured.height))
        guidanceCard.addSubview(guidanceField)
        guidanceCard.styleCard()
        addSubview(guidanceCard)

        preferredHeight = guidanceCard.frame.maxY
        frame.size.height = preferredHeight

        if let cached = Updater.cachedRelease {
            updateState = .available(cached)
        }
        renderUpdateState()
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(syncCachedUpdate),
            name: Updater.availableNotification, object: nil)
        center.addObserver(self, selector: #selector(syncInputMonitoring),
            name: ScreenKeyPreferences.changed, object: nil)
        center.addObserver(self, selector: #selector(syncInputMonitoring),
            name: ScreenKeyPreferences.statusChanged, object: nil)
    }

    private func addRowIcon(_ symbol: String, in view: NSView, centerY: CGFloat) {
        let image = NSImageView(frame: NSRect(x: 18, y: centerY - 9, width: 18, height: 18))
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image.contentTintColor = .secondaryLabelColor
        image.setAccessibilityElement(false)
        view.addSubview(image)
    }

    private func configureButton(_ button: NSButton, title: String, action: Selector, in view: NSView) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = action
        view.addSubview(button)
    }

    @discardableResult
    func refresh() -> Bool {
        let rightEdge = bounds.width - 16
        let axCenterY = permissionRowHeight / 2
        let trusted = AXIsProcessTrusted()
        let changed = lastTrusted != nil && lastTrusted != trusted
        lastTrusted = trusted
        let requested = UserDefaults.standard.bool(forKey: requestKey)
        privacy.isHidden = trusted
        privacy.title = requested ? "打开系统设置" : "请求权限"
        status.frame = NSRect(
            x: 278,
            y: axCenterY - 9,
            width: rightEdge - (trusted ? 0 : 110) - 278,
            height: 19
        )
        status.textColor = trusted ? .systemGreen : .secondaryLabelColor
        status.stringValue = trusted ? "已授权" : "未授权"

        let state = SMAppService.mainApp.status
        login.state = state == .enabled ? .on : .off
        approval.isHidden = state != .requiresApproval

        syncInputMonitoring()
        syncCachedUpdate()
        return changed
    }

    @objc private func syncInputMonitoring() {
        let permission = ScreenKeyPermission.current
        if IsSecureEventInputEnabled() {
            inputStatus.stringValue = "安全输入暂停"
            inputStatus.textColor = .systemOrange
            inputStatus.toolTip = "当前处于 macOS 安全输入状态，已暂停按键监听并清空浮层"
        } else {
            inputStatus.stringValue = permission.title
            inputStatus.toolTip = nil
            switch permission {
            case .granted:
                inputStatus.textColor = .systemGreen
            case .denied:
                inputStatus.textColor = .systemOrange
            case .unknown:
                inputStatus.textColor = .secondaryLabelColor
            }
        }
        inputPrivacy.title = permission == .unknown ? "请求权限" : "打开系统设置"
        inputPrivacy.setAccessibilityLabel("输入监控权限：\(inputPrivacy.title)")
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
        if !UserDefaults.standard.bool(forKey: requestKey) {
            UserDefaults.standard.set(true, forKey: requestKey)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refresh()
    }

    @objc private func requestInputMonitoring() {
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
            let alert = NSAlert(error: error)
            alert.messageText = "无法更改开机启动设置"
            if let window { alert.beginSheetModal(for: window) }
        }
    }
}
