/**
 * [INPUT]: 用户显式启用状态（CFPreferences 权威读写 + 父子 --screen-key-ipc 管道四帧 fail-closed 同步）、Input Monitoring 授权、只读 Core Graphics 事件、输入源变化通知与 ScreenKeyOverlay
 * [OUTPUT]: 按需安装 listen-only 事件 tap、每事件前权威校验本地关闭门禁/跨进程状态/权限/安全输入、仅以键码集合追踪按压状态并把短暂组合键交给浮层
 * [POS]: 菜单栏进程唯一的按键观察入口，服务层不保留任何按键字符；关闭时先发 FKD 锁门禁停 tap 清浮层，仅 CFPreferencesAppSynchronize 成功后发 FKC；仅明确开启且同步成功发 FKE 解锁，普通 FKR 不解锁；半帧 EOF 与 IPC 硬错误均 fail-closed；事件路径逐事件校验安全状态，无事件空闲期由应用切换通知与 0.25s best-effort idle polling（受 macOS/run-loop 调度影响）清理，停用或休眠时零定时唤醒
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import Darwin
import IOKit.hid

enum ScreenKeyDisplayMode: String, CaseIterable {
    case commandOnly
    case modified
    case all

    var title: String {
        switch self {
        case .commandOnly: return "仅显示 Command 组合"
        case .modified: return "显示所有修饰键组合"
        case .all: return "显示全部按键"
        }
    }

    func includes(_ flags: CGEventFlags) -> Bool {
        switch self {
        case .commandOnly: return flags.contains(.maskCommand)
        case .modified: return !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        case .all: return true
        }
    }
}

enum ScreenKeyVisualizer: String, CaseIterable {
    case `default`
    case minimal
    case svelte

    var title: String {
        switch self {
        case .default: return "Default"
        case .minimal: return "Minimal"
        case .svelte: return "Svelte"
        }
    }
}

enum ScreenKeyPermission {
    case granted
    case denied
    case unknown

    static var current: ScreenKeyPermission {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .unknown
        }
    }

    var title: String {
        switch self {
        case .granted: return "已授权"
        case .denied: return "未授权"
        case .unknown: return "尚未决定"
        }
    }

    static func request() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else { return }
        NSWorkspace.shared.open(url)
    }
}

enum ScreenKeySyncSignal {
    case disabled
    case disableCommitted
    case enabled
    case reload
}

enum ScreenKeyChannelEvent: Equatable {
    case disabled
    case disableCommitted
    case enabled
    case reload
    case channelError
}

enum ScreenKeySyncWriter {
    private static let enabled = CommandLine.arguments.contains("--screen-key-ipc")
    private static var configured = false
    private static let disableFrame = Array("\u{1E}FKD\n".utf8)
    private static let disableCommitFrame = Array("\u{1E}FKC\n".utf8)
    private static let enableFrame = Array("\u{1E}FKE\n".utf8)
    private static let reloadFrame = Array("\u{1E}FKR\n".utf8)

    @discardableResult
    static func notifyParent(_ signal: ScreenKeySyncSignal) -> Bool {
        guard enabled else { return true }
        if !configured {
            configured = true
            _ = fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1)
        }
        let bytes: [UInt8]
        switch signal {
        case .disabled: bytes = disableFrame
        case .disableCommitted: bytes = disableCommitFrame
        case .enabled: bytes = enableFrame
        case .reload: bytes = reloadFrame
        }
        return bytes.withUnsafeBufferPointer { buffer in
            guard var base = buffer.baseAddress else { return false }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(STDOUT_FILENO, base, remaining)
                if written > 0 {
                    base = base.advanced(by: written)
                    remaining -= written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

final class ScreenKeyParentChannel {
    private static let disableFrame = Data("\u{1E}FKD\n".utf8)
    private static let disableCommitFrame = Data("\u{1E}FKC\n".utf8)
    private static let enableFrame = Data("\u{1E}FKE\n".utf8)
    private static let reloadFrame = Data("\u{1E}FKR\n".utf8)

    private var readHandle: FileHandle?
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var onEvents: (([ScreenKeyChannelEvent]) -> Void)?

    deinit {
        close()
    }

    @discardableResult
    func attach(handle: FileHandle, onEvents: @escaping ([ScreenKeyChannelEvent]) -> Void) -> Bool {
        close()
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            try? handle.close()
            return false
        }
        readHandle = handle
        self.onEvents = onEvents
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let handler = self.onEvents
            let events = self.drainEvents()
            guard !events.isEmpty else { return }
            handler?(events)
        }
        source.setCancelHandler {
            try? handle.close()
        }
        self.source = source
        source.resume()
        return true
    }

    func drainEvents(closing: Bool = false) -> [ScreenKeyChannelEvent] {
        guard let handle = readHandle else { return [] }
        let fd = handle.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 256)
        var reachedEOF = false
        var hardError = false
        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.append(chunk, count: count)
            } else if count == 0 {
                reachedEOF = true
                break
            } else {
                let code = errno
                if code == EINTR {
                    continue
                }
                if code == EAGAIN || code == EWOULDBLOCK {
                    break
                }
                hardError = true
                break
            }
        }
        var events = consumeBufferedFrames()
        let truncatedAtClose = (reachedEOF || closing) && !buffer.isEmpty
        if hardError || truncatedAtClose {
            events.append(.channelError)
            close()
        } else if events.contains(.channelError) || reachedEOF || closing {
            close()
        }
        return events
    }

    func drainAndClose() -> [ScreenKeyChannelEvent] {
        drainEvents(closing: true)
    }

    func close() {
        onEvents = nil
        buffer.removeAll(keepingCapacity: false)
        readHandle = nil
        if let source {
            self.source = nil
            source.cancel()
        }
    }

    private func consumeBufferedFrames() -> [ScreenKeyChannelEvent] {
        var events = [ScreenKeyChannelEvent]()
        while let start = buffer.firstIndex(of: 0x1E) {
            if start > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<start)
            }
            guard buffer.count >= 5 else { break }
            let prefix = buffer.prefix(5)
            if prefix == Self.disableFrame {
                events.append(.disabled)
                buffer.removeFirst(5)
            } else if prefix == Self.disableCommitFrame {
                events.append(.disableCommitted)
                buffer.removeFirst(5)
            } else if prefix == Self.enableFrame {
                events.append(.enabled)
                buffer.removeFirst(5)
            } else if prefix == Self.reloadFrame {
                events.append(.reload)
                buffer.removeFirst(5)
            } else {
                events.append(.channelError)
                buffer.removeFirst(1)
            }
        }
        if buffer.firstIndex(of: 0x1E) == nil {
            buffer.removeAll(keepingCapacity: false)
        }
        return events
    }
}

enum ScreenKeyPreferences {
    static let changed = Notification.Name("com.geekmai.focuskey.screen-key.changed")
    static let statusChanged = Notification.Name("com.geekmai.focuskey.screen-key.status")

    private static let defaults = UserDefaults.standard
    static var hasToggleShortcut: Bool { toggleShortcut() != nil }
    static var enabled: Bool { authoritativeState().enabled }

    static func authoritativeState() -> (hasToggleShortcut: Bool, enabled: Bool) {
        let hasShortcut = toggleShortcut() != nil
        guard hasShortcut else { return (false, false) }
        let raw = CFPreferencesCopyAppValue("screenKey.enabled" as CFString, kCFPreferencesCurrentApplication)
        return (true, (raw as? NSNumber)?.boolValue ?? false)
    }
    static var mode: ScreenKeyDisplayMode {
        ScreenKeyDisplayMode(rawValue: defaults.string(forKey: "screenKey.mode") ?? "commandOnly") ?? .commandOnly
    }
    static var visualizer: ScreenKeyVisualizer {
        ScreenKeyVisualizer(rawValue: defaults.string(forKey: "screenKey.visualizer") ?? "default") ?? .default
    }
    static var mouseClicks: Bool { defaults.bool(forKey: "screenKey.mouseClicks") }
    static var bezelEnabled: Bool { defaults.object(forKey: "screenKey.bezelEnabled") as? Bool ?? true }
    static var fontSize: CGFloat { CGFloat(defaults.double(forKey: "screenKey.fontSize") == 0 ? 34 : defaults.double(forKey: "screenKey.fontSize")) }
    static var linger: TimeInterval { defaults.double(forKey: "screenKey.linger") == 0 ? 1.2 : defaults.double(forKey: "screenKey.linger") }
    static var fade: TimeInterval { defaults.double(forKey: "screenKey.fade") == 0 ? 0.35 : defaults.double(forKey: "screenKey.fade") }
    static var textColor: NSColor { color(for: "screenKey.textColor", fallback: .white) }
    static var bezelColor: NSColor { color(for: "screenKey.bezelColor", fallback: NSColor(calibratedWhite: 0.08, alpha: 0.88)) }

    static var appearance: ScreenKeyAppearance {
        ScreenKeyAppearance(mode: mode, visualizer: visualizer, fontSize: fontSize,
                            textColor: textColor, bezelColor: bezelColor,
                            bezelEnabled: bezelEnabled, linger: linger, fade: fade)
    }

    @discardableResult
    static func setEnabled(_ value: Bool, requestPermission: Bool = true) -> Bool {
        guard !value || hasToggleShortcut else {
            defaults.set(false, forKey: "screenKey.enabled")
            return synchronizeDisable()
        }
        if !value {
            defaults.set(false, forKey: "screenKey.enabled")
            return synchronizeDisable()
        }
        defaults.set(true, forKey: "screenKey.enabled")
        if requestPermission, ScreenKeyPermission.current != .granted {
            ScreenKeyPermission.request()
        }
        return synchronizeEnable()
    }

    static func set(_ value: Any, for key: String) {
        defaults.set(value, forKey: "screenKey." + key)
        synchronizeReload()
    }

    static func saveColor(_ color: NSColor, for key: String) {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        defaults.set([rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent],
                     forKey: "screenKey." + key)
        synchronizeReload()
    }

    static func color(for key: String, fallback: NSColor) -> NSColor {
        guard let components = defaults.array(forKey: key) as? [Double], components.count == 4 else { return fallback }
        return NSColor(calibratedRed: components[0], green: components[1], blue: components[2], alpha: components[3])
    }

    static func toggleShortcut() -> (key: UInt32, modifiers: UInt32)? {
        guard let raw = CFPreferencesCopyAppValue("screenKey.toggleShortcut" as CFString, kCFPreferencesCurrentApplication) else {
            return (UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey | cmdKey))
        }
        guard let saved = raw as? [String: Any] else { return nil }
        if (saved["cleared"] as? NSNumber)?.boolValue == true { return nil }
        guard let key = (saved["key"] as? NSNumber)?.uint32Value,
              let mods = (saved["mods"] as? NSNumber)?.uint32Value else { return nil }
        return (key, mods)
    }

    static func saveToggleShortcut(key: UInt32, modifiers: UInt32) {
        defaults.set(["key": key, "mods": modifiers], forKey: "screenKey.toggleShortcut")
        synchronizeReload()
    }

    @discardableResult
    static func clearToggleShortcut() -> Bool {
        defaults.set(["cleared": true], forKey: "screenKey.toggleShortcut")
        defaults.set(false, forKey: "screenKey.enabled")
        return synchronizeDisable()
    }

    @discardableResult
    private static func synchronizeDisable() -> Bool {
        // Fail-closed: deliver disable frame before potentially blocking CFPreferences sync,
        // and send FKC only after CFPreferencesAppSynchronize succeeds and cfprefsd confirms enabled=false.
        _ = ScreenKeySyncWriter.notifyParent(.disabled)
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let committed = synced && !authoritativeState().enabled
        if committed {
            _ = ScreenKeySyncWriter.notifyParent(.disableCommitted)
        }
        notifyChanged()
        return committed
    }

    @discardableResult
    private static func synchronizeEnable() -> Bool {
        // Explicit enable: send dedicated FKE only after CFPreferencesAppSynchronize succeeds
        // and authoritative preferences confirm enabled=true; otherwise fail-closed back to disabled.
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let committed = synced && authoritativeState().enabled
        if committed && ScreenKeySyncWriter.notifyParent(.enabled) {
            notifyChanged()
            return true
        }
        defaults.set(false, forKey: "screenKey.enabled")
        _ = synchronizeDisable()
        return false
    }

    private static func synchronizeReload() {
        // Ordinary setting updates (style/mode/shortcut) flush first and send FKR,
        // which never unlocks a parent disabledLatch.
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        if synced {
            _ = ScreenKeySyncWriter.notifyParent(.reload)
            notifyChanged()
        }
    }

    static func notifyChanged() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil,
            userInfo: nil, deliverImmediately: true)
    }
}

struct ScreenKeyAppearance {
    let mode: ScreenKeyDisplayMode
    let visualizer: ScreenKeyVisualizer
    let fontSize: CGFloat
    let textColor: NSColor
    let bezelColor: NSColor
    let bezelEnabled: Bool
    let linger: TimeInterval
    let fade: TimeInterval
}

final class ScreenKeyDisplay: NSObject {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var activeMask: CGEventMask = 0
    private var permissionTimer: Timer?
    private var previousPermission = ScreenKeyPermission.current
    private var shortcut = ScreenKeyToggleShortcut()
    private let overlay = ScreenKeyOverlay()
    private let parentChannel = ScreenKeyParentChannel()
    private var heldKeyCodes = Set<Int>()
    private var chordDisplayed = false
    private var pendingEnabledNotice = false
    private var stopped = false
    private var disabledLatch = false
    private var previousSecureInput = IsSecureEventInputEnabled()
    private var cachedEnabled = false
    private var cachedMode = ScreenKeyPreferences.mode
    private var cachedMouseClicks = ScreenKeyPreferences.mouseClicks
    private var cachedAppearance = ScreenKeyPreferences.appearance

    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { !disabledLatch && ScreenKeyPreferences.enabled }
    var permission: ScreenKeyPermission { ScreenKeyPermission.current }
    var isCapturing: Bool { tap.map(CFMachPortIsValid) ?? false }

    func start() {
        stopped = false
        disabledLatch = false
        shortcut.onToggle = { [weak self] in self?.toggle() }
        ScreenKeyKeyLabels.startObservingKeyboardLayout()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload),
            name: ScreenKeyPreferences.changed, object: nil)
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(self, selector: #selector(pauseForSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(reload),
            name: NSWorkspace.didWakeNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(checkPermissionOnWorkspaceChange),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        reload()
    }

    func stop() {
        stopped = true
        parentChannel.close()
        stopPermissionTimer()
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        shortcut.detach()
        removeTap()
        overlay.clear()
        clearTransientState()
    }

    func attachSettingsChannel(_ readHandle: FileHandle) {
        detachSettingsChannel()
        let attached = parentChannel.attach(handle: readHandle) { [weak self] events in
            self?.handleChannelEvents(events)
        }
        if !attached {
            failClosedFromChannelError()
        }
    }

    func detachSettingsChannel() {
        let events = parentChannel.drainAndClose()
        if !events.isEmpty && !stopped {
            _ = applyChannelEvents(events)
        }
    }

    private func handleChannelEvents(_ events: [ScreenKeyChannelEvent]) {
        guard !stopped else { return }
        if applyChannelEvents(events) {
            reload()
        }
    }

    @discardableResult
    private func applyChannelEvents(_ events: [ScreenKeyChannelEvent]) -> Bool {
        var needsReload = false
        for event in events {
            switch event {
            case .disabled:
                disabledLatch = true
                needsReload = false
                forceTeardown(detachShortcut: true)
            case .disableCommitted:
                needsReload = false
                let state = ScreenKeyPreferences.authoritativeState()
                if !state.enabled {
                    disabledLatch = false
                    shortcut.refresh()
                    forceTeardown(detachShortcut: !state.hasToggleShortcut)
                } else {
                    disabledLatch = true
                    forceTeardown(detachShortcut: true)
                }
            case .enabled:
                let state = ScreenKeyPreferences.authoritativeState()
                if state.enabled {
                    disabledLatch = false
                    needsReload = true
                } else {
                    disabledLatch = true
                    needsReload = false
                    forceTeardown(detachShortcut: !state.hasToggleShortcut)
                }
            case .reload:
                // Ordinary settings/style reloads never unlock a latched fail-closed state.
                if !disabledLatch {
                    needsReload = true
                }
            case .channelError:
                needsReload = false
                failClosedFromChannelError()
            }
        }
        return needsReload
    }

    private func forceTeardown(detachShortcut: Bool) {
        cachedEnabled = false
        previousPermission = ScreenKeyPermission.current
        previousSecureInput = IsSecureEventInputEnabled()
        stopPermissionTimer()
        if detachShortcut {
            shortcut.detach()
        }
        removeTap()
        clearTransientState()
        overlay.clear()
        publishStatus()
    }

    private func failClosedFromChannelError() {
        disabledLatch = true
        forceTeardown(detachShortcut: true)
    }

    func toggle() {
        let state = ScreenKeyPreferences.authoritativeState()
        guard state.hasToggleShortcut else {
            disabledLatch = true
            pendingEnabledNotice = false
            forceTeardown(detachShortcut: true)
            let committed = ScreenKeyPreferences.setEnabled(false, requestPermission: false)
            if committed && !ScreenKeyPreferences.authoritativeState().enabled {
                disabledLatch = false
            }
            return
        }
        let next = !(state.enabled && !disabledLatch)
        if !next {
            disabledLatch = true
            pendingEnabledNotice = false
            forceTeardown(detachShortcut: false)
            let committed = ScreenKeyPreferences.setEnabled(false)
            if committed && !ScreenKeyPreferences.authoritativeState().enabled {
                disabledLatch = false
            }
            return
        }
        let committed = ScreenKeyPreferences.setEnabled(true)
        guard committed, ScreenKeyPreferences.authoritativeState().enabled else {
            disabledLatch = true
            pendingEnabledNotice = false
            forceTeardown(detachShortcut: !ScreenKeyPreferences.authoritativeState().hasToggleShortcut)
            return
        }
        disabledLatch = false
        pendingEnabledNotice = true
        reload()
    }

    @objc func reload() {
        guard !stopped else { return }
        let channelEvents = parentChannel.drainEvents()
        if !channelEvents.isEmpty {
            _ = applyChannelEvents(channelEvents)
        }
        if disabledLatch {
            forceTeardown(detachShortcut: true)
            return
        }
        let showEnabledNotice = pendingEnabledNotice
        pendingEnabledNotice = false
        shortcut.refresh()
        let state = ScreenKeyPreferences.authoritativeState()
        cachedEnabled = state.enabled
        cachedMode = ScreenKeyPreferences.mode
        cachedMouseClicks = ScreenKeyPreferences.mouseClicks
        cachedAppearance = ScreenKeyPreferences.appearance
        previousPermission = ScreenKeyPermission.current
        previousSecureInput = IsSecureEventInputEnabled()

        guard cachedEnabled else {
            forceTeardown(detachShortcut: !state.hasToggleShortcut)
            return
        }
        startPermissionTimerIfNeeded()
        guard previousPermission == .granted, !previousSecureInput else {
            removeTap()
            clearTransientState()
            overlay.clear()
            publishStatus()
            return
        }
        guard installTap() else {
            clearTransientState()
            overlay.clear()
            publishStatus()
            return
        }
        if showEnabledNotice {
            overlay.showEnabledNotice("按键屏幕显示开启", appearance: cachedAppearance)
        } else {
            overlay.configure(cachedAppearance)
        }
        publishStatus()
    }

    @objc private func pauseForSleep() {
        stopPermissionTimer()
        removeTap()
        overlay.clear()
        clearTransientState()
        publishStatus()
    }

    @objc private func checkPermissionOnWorkspaceChange() {
        guard cachedEnabled, !stopped else { return }
        refreshPermissionState()
    }

    private func startPermissionTimerIfNeeded() {
        guard permissionTimer == nil else { return }
        // 0.25s best-effort idle polling while active; actual firing depends on macOS / run-loop scheduling.
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refreshPermissionState()
        }
        timer.tolerance = 0.05
        permissionTimer = timer
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    private func refreshPermissionState() {
        let current = ScreenKeyPermission.current
        let secure = IsSecureEventInputEnabled()
        let enabledNow = !disabledLatch && ScreenKeyPreferences.enabled
        if disabledLatch || current != previousPermission || secure != previousSecureInput || enabledNow != cachedEnabled {
            previousPermission = current
            previousSecureInput = secure
            reload()
        }
    }

    @discardableResult
    private func installTap() -> Bool {
        var mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        if ScreenKeyPreferences.mouseClicks {
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
                | (1 << CGEventType.otherMouseDown.rawValue)
        }
        if let tap, CFMachPortIsValid(tap), activeMask == mask {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        removeTap()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
            options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<ScreenKeyDisplay>.fromOpaque(context).takeUnretainedValue()
                owner.receive(type, event)
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        self.source = source
        activeMask = mask
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            removeTap()
            return false
        }
        return true
    }

    private func removeTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        activeMask = 0
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        let channelEvents = parentChannel.drainEvents()
        let needsAsyncReload = !channelEvents.isEmpty && applyChannelEvents(channelEvents)
        if disabledLatch {
            if tap != nil {
                forceTeardown(detachShortcut: true)
            } else {
                overlay.clear()
                clearTransientState()
            }
            return
        }
        let state = ScreenKeyPreferences.authoritativeState()
        let permission = ScreenKeyPermission.current
        let secureInput = IsSecureEventInputEnabled()
        guard state.enabled, permission == .granted, !secureInput else {
            cachedEnabled = state.enabled
            previousPermission = permission
            previousSecureInput = secureInput
            if !state.enabled {
                stopPermissionTimer()
                if !state.hasToggleShortcut {
                    shortcut.detach()
                }
            }
            removeTap()
            overlay.clear()
            clearTransientState()
            publishStatus()
            return
        }
        if needsAsyncReload {
            cachedMode = ScreenKeyPreferences.mode
            cachedMouseClicks = ScreenKeyPreferences.mouseClicks
            cachedAppearance = ScreenKeyPreferences.appearance
            DispatchQueue.main.async { [weak self] in
                self?.reload()
            }
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let mods = modifierLabels(flags)
        switch type {
        case .keyDown:
            guard cachedMode.includes(flags) else { break }
            let keyLabel = ScreenKeyKeyLabels.label(for: keyCode, flags: flags)
            let tokens = buildChordTokens(keyCode: keyCode, keyLabel: keyLabel, flags: flags, modifiers: mods)
            heldKeyCodes.insert(keyCode)
            chordDisplayed = true
            overlay.keyDown(tokens: tokens, isModifierOnly: false, modifiers: mods,
                            appearance: cachedAppearance)
        case .keyUp:
            heldKeyCodes.remove(keyCode)
            if heldKeyCodes.isEmpty && mods.isEmpty {
                chordDisplayed = false
            }
            overlay.keyUp(hasHeldKeys: !heldKeyCodes.isEmpty || !mods.isEmpty, modifiers: mods,
                          appearance: cachedAppearance)
        case .flagsChanged:
            guard let keyLabel = ScreenKeyKeyLabels.modifier(for: keyCode) else { break }
            let active = isModifierActive(keyCode: keyCode, flags: flags)
            if active {
                var preview = mods
                if (keyCode == 57 || keyCode == 63) && !preview.contains(keyLabel) {
                    preview.append(keyLabel)
                }
                if cachedMode.includes(flags), !preview.isEmpty {
                    chordDisplayed = false
                    overlay.keyDown(tokens: preview, isModifierOnly: true, modifiers: mods,
                                    appearance: cachedAppearance)
                }
            } else {
                if mods.isEmpty && heldKeyCodes.isEmpty {
                    chordDisplayed = false
                }
                if !chordDisplayed, cachedMode.includes(flags), !mods.isEmpty {
                    overlay.keyDown(tokens: mods, isModifierOnly: true, modifiers: mods,
                                    appearance: cachedAppearance)
                } else {
                    overlay.keyUp(hasHeldKeys: !heldKeyCodes.isEmpty || (!chordDisplayed && !mods.isEmpty),
                                  modifiers: mods, appearance: cachedAppearance)
                }
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard cachedMouseClicks else { break }
            let clickLabel = type == .leftMouseDown ? "左键" : (type == .rightMouseDown ? "右键" : "中键")
            let tokens = mods + [clickLabel]
            chordDisplayed = true
            overlay.mouseClick(tokens: tokens, modifiers: mods, appearance: cachedAppearance)
        default:
            break
        }
    }

    private func buildChordTokens(keyCode: Int, keyLabel: String, flags: CGEventFlags, modifiers: [String]) -> [String] {
        let hasPrimaryModifier = !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        if hasPrimaryModifier {
            return modifiers + [keyLabel]
        }
        if flags.contains(.maskShift) {
            if cachedMode == .modified || ScreenKeyKeyLabels.isSpecialOrFunctionKey(keyCode) {
                return ["⇧", keyLabel]
            }
            return [keyLabel]
        }
        return [keyLabel]
    }

    private func isModifierActive(keyCode: Int, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case 54, 55: return flags.contains(.maskCommand)
        case 56, 60: return flags.contains(.maskShift)
        case 58, 61: return flags.contains(.maskAlternate)
        case 59, 62: return flags.contains(.maskControl)
        case 57: return flags.contains(.maskAlphaShift)
        case 63: return flags.contains(.maskSecondaryFn)
        default: return false
        }
    }

    private func modifierLabels(_ flags: CGEventFlags) -> [String] {
        var values = [String]()
        if flags.contains(.maskControl) { values.append("⌃") }
        if flags.contains(.maskAlternate) { values.append("⌥") }
        if flags.contains(.maskShift) { values.append("⇧") }
        if flags.contains(.maskCommand) { values.append("⌘") }
        return values
    }

    private func clearTransientState() {
        heldKeyCodes.removeAll(keepingCapacity: false)
        chordDisplayed = false
        pendingEnabledNotice = false
    }

    private func publishStatus() {
        onStatusChange?()
        NotificationCenter.default.post(name: ScreenKeyPreferences.statusChanged, object: self)
    }
}

enum ScreenKeyKeyLabels {
    private static var cachedLayoutData: CFData?
    private static var observerToken: NSObjectProtocol?

    static func startObservingKeyboardLayout() {
        guard observerToken == nil else { return }
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observerToken = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            cachedLayoutData = nil
        }
    }

    private static func currentLayoutData() -> CFData? {
        if let cachedLayoutData { return cachedLayoutData }
        startObservingKeyboardLayout()
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = unsafeBitCast(raw, to: CFData.self)
        cachedLayoutData = data
        return data
    }

    private static let special: [Int: String] = [
        36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 53: "⎋", 57: "⇪",
        115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑", 63: "Fn"
    ]

    static func modifier(for code: Int) -> String? {
        switch code {
        case 54, 55: return "⌘"
        case 56, 60: return "⇧"
        case 58, 61: return "⌥"
        case 59, 62: return "⌃"
        case 57: return "⇪"
        case 63: return "Fn"
        default: return nil
        }
    }

    static func isSpecialOrFunctionKey(_ code: Int) -> Bool {
        special[code] != nil || functionKey(code) != nil
    }

    static func label(for code: Int, flags: CGEventFlags) -> String {
        if let value = special[code] { return value }
        if let fn = functionKey(code) { return fn }
        guard let layout = currentLayoutData(),
              let bytes = CFDataGetBytePtr(layout) else {
            return "按键"
        }
        let pointer = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let hasChordModifier = !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        let shiftActive = flags.contains(.maskShift) || flags.contains(.maskAlphaShift)
        let modifiers: UInt32 = hasChordModifier ? 0 : UInt32(shiftActive ? shiftKey : 0) >> 8
        let status = UCKeyTranslate(pointer, UInt16(code), UInt16(kUCKeyActionDown), modifiers,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKeyState, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return "按键" }
        let value = String(utf16CodeUnits: characters, count: Int(length))
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { return "按键" }
        return hasChordModifier ? value.uppercased() : value
    }

    private static func functionKey(_ code: Int) -> String? {
        let keys: [Int: String] = [122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",
            98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",105:"F13",107:"F14",113:"F15"]
        return keys[code]
    }
}

private final class ScreenKeyToggleShortcut {
    private static var sharedHandler: EventHandlerRef?
    private static weak var owner: ScreenKeyToggleShortcut?
    private var registration: EventHotKeyRef?
    var onToggle: (() -> Void)?

    func refresh() {
        detach()
        guard let shortcut = ScreenKeyPreferences.toggleShortcut() else { return }
        guard Self.installHandler() == noErr else { return }
        var registered: EventHotKeyRef?
        let result = RegisterEventHotKey(shortcut.key, shortcut.modifiers,
            EventHotKeyID(signature: 0x464B5344, id: 1), GetApplicationEventTarget(), 0, &registered)
        guard result == noErr else { return }
        registration = registered
        Self.owner = self
    }

    func detach() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        if Self.owner === self { Self.owner = nil }
    }

    private static func installHandler() -> OSStatus {
        if sharedHandler != nil { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                id.signature == 0x464B5344, id.id == 1, let owner = ScreenKeyToggleShortcut.owner else {
                return OSStatus(eventNotHandledErr)
            }
            owner.onToggle?()
            return noErr
        }, 1, &spec, nil, &sharedHandler)
    }
}
