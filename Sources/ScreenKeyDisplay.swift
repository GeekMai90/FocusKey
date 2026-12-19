/**
 * [INPUT]: 用户显式启用状态（CFPreferences 权威读写 + 父子 --screen-key-ipc 管道五帧 fail-closed 同步）、Input Monitoring 授权、只读 Core Graphics 事件、输入源变化通知与 ScreenKeyOverlay
 * [OUTPUT]: 开关状态提示独立于按键内容，过滤启动热键尾部事件；按需安装 listen-only 事件 tap、每事件前权威校验本地通道故障/关闭门禁/跨进程状态/权限/安全输入、仅以键码集合追踪按压状态并把短暂组合键交给浮层
 * [POS]: 监听成功后才创建浮层，停止监听时清理并释放；菜单栏进程唯一的按键观察入口，服务层不保留任何按键字符；在 reload() 通过门禁与权威 enabled 判定并读取当前权限与安全输入状态之后、安装 event tap 之前启动 0.25s best-effort idle polling（停用、进入门禁或休眠时零定时唤醒），仅授权且非安全输入时创建只读 tap，且仅在成功安装 tap 后展示开启提示；子进程关闭先写 FKD 请求再同步（无同步前 ACK，不保证父进程清浮层先于子进程同步完成），父进程收 FKD 后锁门禁、detach 运行时热键、停 tap 并清浮层；仅同步成功且权威 enabled=false 后发 FKC；在该关闭提交路径上，父进程同时满足 !channelFailed && !state.enabled 时解普通 disabledLatch 并调用 shortcut.refresh() 尝试按配置重注册热键（清空、存在 channelFailed 或权威状态未关闭时保持 detach）；菜单栏本地 toggle() 关闭起初保留配置与运行时热键，后续普通 reload()/refresh() 会先 detach 再尝试重注册，Carbon handler/热键注册失败时即使有配置且无门禁也可保持未注册，FKD 未确认或终止性 channelFailed 亦保持未注册（普通 FKR 同步失败不通知父进程也不注销热键）；publishStatus() 通过本地 NotificationCenter.default 发 statusChanged（进程内），跨进程变更由 DistributedNotificationCenter 发 changed；仅明确开启且同步+写管道成功发 FKE，普通 FKR 同步失败仅回滚该偏好并报 UI 错误且不解锁门禁，正常退出发 FKB 区分预期与意外空 EOF；写管道失败立即关闭 STDOUT_FILENO 制造意外 EOF 并向调用方/UI 返回失败；父进程关闭 read end 区分正常 FKB 排空关闭（不置故障门禁）、IPC 终止性故障先停 tap 清 HUD 置 channelFailed+disabledLatch 再关读端、以及 stop() 退出先停 tap 清浮层再关读端；异常通道实例终止失效，终止性 channelFailed 仅可由重启菜单栏进程、菜单栏本地显式 toggle() 开启且同步确认或新建健康管道的显式 FKE 且权威状态确认后恢复；事件路径逐事件校验安全状态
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
    case gracefulClose
}

enum ScreenKeyChannelEvent: Equatable {
    case disabled
    case disableCommitted
    case enabled
    case reload
    case gracefulClose
    case channelError
}

enum ScreenKeySyncWriter {
    private static let enabled = CommandLine.arguments.contains("--screen-key-ipc")
    private static var configured = false
    private static var writerBroken = false
    private static var stdoutClosed = false
    private static var gracefulCloseSent = false
    private static let disableFrame = Array("\u{1E}FKD\n".utf8)
    private static let disableCommitFrame = Array("\u{1E}FKC\n".utf8)
    private static let enableFrame = Array("\u{1E}FKE\n".utf8)
    private static let reloadFrame = Array("\u{1E}FKR\n".utf8)
    private static let gracefulCloseFrame = Array("\u{1E}FKB\n".utf8)

    @discardableResult
    static func notifyParent(_ signal: ScreenKeySyncSignal) -> Bool {
        guard enabled else { return true }
        guard !writerBroken else { return false }
        if !configured {
            guard fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) >= 0 else {
                writerBroken = true
                return false
            }
            configured = true
        }
        let bytes: [UInt8]
        switch signal {
        case .disabled: bytes = disableFrame
        case .disableCommitted: bytes = disableCommitFrame
        case .enabled: bytes = enableFrame
        case .reload: bytes = reloadFrame
        case .gracefulClose: bytes = gracefulCloseFrame
        }
        let ok = bytes.withUnsafeBufferPointer { buffer in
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
        if !ok {
            writerBroken = true
        }
        return ok
    }

    static func notifyGracefulClose() {
        guard enabled, !writerBroken, !gracefulCloseSent else { return }
        gracefulCloseSent = true
        _ = notifyParent(.gracefulClose)
    }

    static func closeBrokenPipe() {
        guard enabled else { return }
        writerBroken = true
        if !stdoutClosed {
            stdoutClosed = true
            // Close stdout without FKB so the parent holding the read end observes an unexpected EOF -> fail-closed.
            _ = Darwin.close(STDOUT_FILENO)
        }
    }
}

struct ScreenKeyChannelDrainResult {
    let events: [ScreenKeyChannelEvent]
    let shouldClose: Bool
}

final class ScreenKeyParentChannel {
    private static let disableFrame = Data("\u{1E}FKD\n".utf8)
    private static let disableCommitFrame = Data("\u{1E}FKC\n".utf8)
    private static let enableFrame = Data("\u{1E}FKE\n".utf8)
    private static let reloadFrame = Data("\u{1E}FKR\n".utf8)
    private static let gracefulCloseFrame = Data("\u{1E}FKB\n".utf8)

    private var readHandle: FileHandle?
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var onReadable: (() -> Void)?
    private var sawGracefulClose = false
    private var failed = false

    var hasFailed: Bool { failed }

    deinit {
        close()
    }

    /// Configures non-blocking read on `handle` and monitors readability on `.main`.
    /// On failure, leaves closing `handle` to the caller so the parent can stop the tap,
    /// clear the HUD, and latch `channelFailed` BEFORE closing the read end.
    @discardableResult
    func attach(handle: FileHandle, onReadable: @escaping () -> Void) -> Bool {
        close()
        failed = false
        sawGracefulClose = false
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            failed = true
            return false
        }
        readHandle = handle
        self.onReadable = onReadable
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            self?.onReadable?()
        }
        source.setCancelHandler {
            try? handle.close()
        }
        self.source = source
        source.resume()
        return true
    }

    /// Drains all currently readable frames without closing the read end yet;
    /// the caller must apply events (on terminal error/unexpected EOF: stopping tap,
    /// clearing HUD, and latching channelFailed + disabledLatch; on graceful FKB close:
    /// draining cleanly without latching) BEFORE calling `close()` when `shouldClose == true`.
    func drainEvents(closing: Bool = false) -> ScreenKeyChannelDrainResult {
        guard let handle = readHandle else {
            return ScreenKeyChannelDrainResult(events: [], shouldClose: false)
        }
        if failed {
            return ScreenKeyChannelDrainResult(events: [.channelError], shouldClose: true)
        }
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
        let events = consumeBufferedFrames()
        let malformed = events.contains(.channelError)
        let truncatedAtClose = (reachedEOF || closing) && !buffer.isEmpty
        let unexpectedEOF = (reachedEOF || closing) && !sawGracefulClose
        if hardError || malformed || truncatedAtClose || unexpectedEOF {
            failed = true
            buffer.removeAll(keepingCapacity: false)
            return ScreenKeyChannelDrainResult(events: [.channelError], shouldClose: true)
        }
        return ScreenKeyChannelDrainResult(events: events, shouldClose: reachedEOF || closing)
    }

    func resetClosedFailureState() {
        guard readHandle == nil, source == nil else { return }
        failed = false
    }

    func close() {
        onReadable = nil
        buffer.removeAll(keepingCapacity: false)
        readHandle = nil
        if let source {
            self.source = nil
            source.cancel()
        }
    }

    private func consumeBufferedFrames() -> [ScreenKeyChannelEvent] {
        var events = [ScreenKeyChannelEvent]()
        while !buffer.isEmpty {
            if sawGracefulClose {
                buffer.removeAll(keepingCapacity: false)
                return [.channelError]
            }
            guard buffer.first == 0x1E else {
                buffer.removeAll(keepingCapacity: false)
                return [.channelError]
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
            } else if prefix == Self.gracefulCloseFrame {
                sawGracefulClose = true
                events.append(.gracefulClose)
                buffer.removeFirst(5)
            } else {
                buffer.removeAll(keepingCapacity: false)
                return [.channelError]
            }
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

    @discardableResult
    static func set(_ value: Any, for key: String) -> Bool {
        let fullKey = "screenKey." + key
        let previous = CFPreferencesCopyAppValue(fullKey as CFString, kCFPreferencesCurrentApplication)
        defaults.set(value, forKey: fullKey)
        return synchronizeReload(restoringKey: fullKey, previousValue: previous)
    }

    @discardableResult
    static func saveColor(_ color: NSColor, for key: String) -> Bool {
        let fullKey = "screenKey." + key
        let previous = CFPreferencesCopyAppValue(fullKey as CFString, kCFPreferencesCurrentApplication)
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        defaults.set([rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent],
                     forKey: fullKey)
        return synchronizeReload(restoringKey: fullKey, previousValue: previous)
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

    @discardableResult
    static func saveToggleShortcut(key: UInt32, modifiers: UInt32) -> Bool {
        let fullKey = "screenKey.toggleShortcut"
        let previous = CFPreferencesCopyAppValue(fullKey as CFString, kCFPreferencesCurrentApplication)
        defaults.set(["key": key, "mods": modifiers], forKey: fullKey)
        return synchronizeReload(restoringKey: fullKey, previousValue: previous)
    }

    @discardableResult
    static func clearToggleShortcut() -> Bool {
        defaults.set(["cleared": true], forKey: "screenKey.toggleShortcut")
        defaults.set(false, forKey: "screenKey.enabled")
        return synchronizeDisable()
    }

    @discardableResult
    private static func synchronizeDisable() -> Bool {
        // Fail-closed: deliver FKD before potentially blocking CFPreferences sync.
        // If FKD write fails, close stdout without FKB (unexpected EOF -> parent fail-closed),
        // best-effort flush false without sending FKC, and return false so caller/UI reports unconfirmed.
        guard ScreenKeySyncWriter.notifyParent(.disabled) else {
            ScreenKeySyncWriter.closeBrokenPipe()
            _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            notifyChanged()
            return false
        }
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let committed = synced && !authoritativeState().enabled
        guard committed else {
            notifyChanged()
            return false
        }
        guard ScreenKeySyncWriter.notifyParent(.disableCommitted) else {
            ScreenKeySyncWriter.closeBrokenPipe()
            notifyChanged()
            return false
        }
        notifyChanged()
        return true
    }

    @discardableResult
    private static func synchronizeEnable() -> Bool {
        // Explicit enable: flush to cfprefsd first, verify enabled=true, and send dedicated FKE.
        // Sync or pipe write failure rolls back to false, closes broken pipe if needed, and returns false.
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let committed = synced && authoritativeState().enabled
        if committed {
            if ScreenKeySyncWriter.notifyParent(.enabled) {
                notifyChanged()
                return true
            }
            defaults.set(false, forKey: "screenKey.enabled")
            ScreenKeySyncWriter.closeBrokenPipe()
            _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            notifyChanged()
            return false
        }
        defaults.set(false, forKey: "screenKey.enabled")
        _ = synchronizeDisable()
        return false
    }

    @discardableResult
    private static func synchronizeReload(restoringKey key: String, previousValue: CFPropertyList?) -> Bool {
        // Ordinary setting updates (style/mode/shortcut) flush first and verify CFPreferencesAppSynchronize.
        // On persistence failure, roll back the local preference value; on pipe write failure, close broken pipe
        // without FKB (unexpected EOF -> parent fail-closed). FKR never unlocks disabledLatch or channelFailed.
        let synced = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        guard synced else {
            if let previousValue {
                defaults.set(previousValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            return false
        }
        guard ScreenKeySyncWriter.notifyParent(.reload) else {
            ScreenKeySyncWriter.closeBrokenPipe()
            notifyChanged()
            return false
        }
        notifyChanged()
        return true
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

// 开始监听时触发键已经按下。修饰键可能先松开，此时字母键仍可能产生重复帧。
// 直到新的主动输入才结束过滤，不设置会吞掉正常快捷键的固定静默期。
struct ScreenKeyOpeningGesture {
    private var key: Int?
    var pending: Bool { key != nil }

    init(key: Int? = nil) { self.key = key }

    mutating func suppress(_ type: CGEventType, keyCode: Int, flags: CGEventFlags, repeating: Bool) -> Bool {
        guard let key else { return false }
        if type == .keyDown && repeating && keyCode == key { return true }
        if type == .keyUp { return true }
        if type == .flagsChanged && !Self.isModifierActive(keyCode: keyCode, flags: flags) { return true }
        self.key = nil
        return false
    }

    static func isModifierActive(keyCode: Int, flags: CGEventFlags) -> Bool {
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
}

final class ScreenKeyDisplay: NSObject {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var activeMask: CGEventMask = 0
    private var permissionTimer: Timer?
    private var previousPermission = ScreenKeyPermission.current
    private var shortcut = ScreenKeyToggleShortcut()
    private var overlay: ScreenKeyOverlay?
    private let notice = ScreenKeyNotice()
    private var openingGesture = ScreenKeyOpeningGesture()
    private let parentChannel = ScreenKeyParentChannel()
    private var heldKeyCodes = Set<Int>()
    private var chordDisplayed = false
    private var pendingEnabledNotice = false
    private var stopped = false
    private var disabledLatch = false
    private var channelFailed = false
    private var previousSecureInput = IsSecureEventInputEnabled()
    private var cachedEnabled = false
    private var cachedMode = ScreenKeyPreferences.mode
    private var cachedMouseClicks = ScreenKeyPreferences.mouseClicks
    private var cachedAppearance = ScreenKeyPreferences.appearance

    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { !disabledLatch && !channelFailed && ScreenKeyPreferences.enabled }
    var permission: ScreenKeyPermission { ScreenKeyPermission.current }
    var isCapturing: Bool { tap.map(CFMachPortIsValid) ?? false }

    func start() {
        stopped = false
        disabledLatch = false
        channelFailed = false
        shortcut.onToggle = { [weak self] in self?.toggle(fromShortcut: true) }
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
        notice.dismiss()
        stopped = true
        stopPermissionTimer()
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        shortcut.detach()
        removeTap()
        releaseOverlay()
        clearTransientState()
        parentChannel.close()
    }

    func attachSettingsChannel(_ readHandle: FileHandle) {
        detachSettingsChannel()
        let attached = parentChannel.attach(handle: readHandle) { [weak self] in
            self?.handleChannelReadable()
        }
        if !attached {
            // Stop tap, clear HUD, and latch channelFailed BEFORE closing readHandle.
            failClosedFromChannelError()
            try? readHandle.close()
        }
    }

    func detachSettingsChannel() {
        _ = drainChannelAndApply(closing: true)
    }

    private func handleChannelReadable() {
        guard !stopped else { return }
        if drainChannelAndApply(closing: false) {
            reload()
        }
    }

    /// Drains pending pipe frames, applies them (stopping tap, clearing HUD, and latching
    /// channelFailed on any error/unexpected EOF) strictly BEFORE closing the read end.
    @discardableResult
    private func drainChannelAndApply(closing: Bool) -> Bool {
        let result = parentChannel.drainEvents(closing: closing)
        var needsReload = false
        if !result.events.isEmpty && !stopped {
            needsReload = applyChannelEvents(result.events)
        }
        if result.shouldClose {
            parentChannel.close()
        }
        return needsReload
    }

    @discardableResult
    private func applyChannelEvents(_ events: [ScreenKeyChannelEvent]) -> Bool {
        // Error-first: any channelError or broken active channel overrides the entire batch.
        if parentChannel.hasFailed || events.contains(.channelError) {
            failClosedFromChannelError()
            return false
        }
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
                if !channelFailed && !state.enabled {
                    disabledLatch = false
                    shortcut.refresh()
                    forceTeardown(detachShortcut: !state.hasToggleShortcut)
                } else {
                    disabledLatch = true
                    forceTeardown(detachShortcut: true)
                }
            case .enabled:
                // Explicit recovery from a newly attached healthy pipe requires authoritative enabled=true.
                let state = ScreenKeyPreferences.authoritativeState()
                if state.enabled {
                    channelFailed = false
                    disabledLatch = false
                    needsReload = true
                } else {
                    disabledLatch = true
                    needsReload = false
                    forceTeardown(detachShortcut: !state.hasToggleShortcut)
                }
            case .reload:
                // Ordinary settings/style reloads never unlock disabledLatch or channelFailed.
                if !disabledLatch && !channelFailed {
                    needsReload = true
                }
            case .gracefulClose:
                break
            case .channelError:
                failClosedFromChannelError()
                return false
            }
        }
        return needsReload
    }

    private func releaseOverlay() {
        if overlay != nil { notice.dismiss() }
        overlay?.clear()
        overlay = nil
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
        releaseOverlay()
        publishStatus()
    }

    private func failClosedFromChannelError() {
        notice.dismiss()
        channelFailed = true
        disabledLatch = true
        forceTeardown(detachShortcut: true)
    }

    func toggle(fromShortcut: Bool = false) {
        notice.dismiss()
        let state = ScreenKeyPreferences.authoritativeState()
        guard state.hasToggleShortcut else {
            disabledLatch = true
            pendingEnabledNotice = false
            forceTeardown(detachShortcut: true)
            let committed = ScreenKeyPreferences.setEnabled(false, requestPermission: false)
            if committed && !ScreenKeyPreferences.authoritativeState().enabled && !channelFailed {
                disabledLatch = false
            }
            return
        }
        let next = !(state.enabled && !disabledLatch && !channelFailed)
        if !next {
            let anchor = overlay?.frame
            disabledLatch = true
            pendingEnabledNotice = false
            forceTeardown(detachShortcut: false)
            let committed = ScreenKeyPreferences.setEnabled(false)
            if committed && !ScreenKeyPreferences.authoritativeState().enabled && !channelFailed {
                disabledLatch = false
                notice.show(enabled: false, near: anchor)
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
        channelFailed = false
        disabledLatch = false
        parentChannel.resetClosedFailureState()
        if fromShortcut, let shortcut = ScreenKeyPreferences.toggleShortcut() {
            openingGesture = ScreenKeyOpeningGesture(key: Int(shortcut.key))
        }
        pendingEnabledNotice = true
        reload()
    }

    @objc func reload() {
        guard !stopped else { return }
        _ = drainChannelAndApply(closing: false)
        if disabledLatch || channelFailed {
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
            releaseOverlay()
            publishStatus()
            return
        }
        guard installTap() else {
            clearTransientState()
            releaseOverlay()
            publishStatus()
            return
        }
        let overlay = self.overlay ?? ScreenKeyOverlay()
        self.overlay = overlay
        overlay.configure(cachedAppearance)
        if showEnabledNotice {
            notice.show(enabled: true, near: overlay.frame)
        }
        publishStatus()
    }

    @objc private func pauseForSleep() {
        notice.dismiss()
        stopPermissionTimer()
        removeTap()
        releaseOverlay()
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
        let enabledNow = !disabledLatch && !channelFailed && ScreenKeyPreferences.enabled
        if disabledLatch || channelFailed || current != previousPermission || secure != previousSecureInput || enabledNow != cachedEnabled {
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
        let needsAsyncReload = drainChannelAndApply(closing: false)
        if disabledLatch || channelFailed {
            if tap != nil {
                forceTeardown(detachShortcut: true)
            } else {
                releaseOverlay()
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
            releaseOverlay()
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
        guard let overlay else { return }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if openingGesture.pending {
            let repeating = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if openingGesture.suppress(type, keyCode: keyCode, flags: flags, repeating: repeating) { return }
        }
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
            let active = ScreenKeyOpeningGesture.isModifierActive(keyCode: keyCode, flags: flags)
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

    private func modifierLabels(_ flags: CGEventFlags) -> [String] {
        var values = [String]()
        if flags.contains(.maskControl) { values.append("⌃") }
        if flags.contains(.maskAlternate) { values.append("⌥") }
        if flags.contains(.maskShift) { values.append("⇧") }
        if flags.contains(.maskCommand) { values.append("⌘") }
        return values
    }

    private func clearTransientState() {
        openingGesture = ScreenKeyOpeningGesture()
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
