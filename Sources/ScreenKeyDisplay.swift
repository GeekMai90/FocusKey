/**
 * [INPUT]: 用户显式启用状态、Input Monitoring 授权、只读 Core Graphics 事件与 ScreenKeyOverlay
 * [OUTPUT]: 按需安装 listen-only 事件 tap、映射当前键盘布局并把短暂事件交给浮层
 * [POS]: 菜单栏进程唯一的按键观察入口，权限/安全输入任一不满足时不创建 tap，字符只流向内存浮层
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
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

enum ScreenKeyPreferences {
    static let changed = Notification.Name("com.geekmai.focuskey.screen-key.changed")
    static let statusChanged = Notification.Name("com.geekmai.focuskey.screen-key.status")

    private static let defaults = UserDefaults.standard
    static var enabled: Bool { defaults.bool(forKey: "screenKey.enabled") }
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

    static func setEnabled(_ value: Bool, requestPermission: Bool = true) {
        defaults.set(value, forKey: "screenKey.enabled")
        if value, requestPermission, ScreenKeyPermission.current != .granted {
            ScreenKeyPermission.request()
        }
        notifyChanged()
    }

    static func set(_ value: Any, for key: String) {
        defaults.set(value, forKey: "screenKey." + key)
        notifyChanged()
    }

    static func saveColor(_ color: NSColor, for key: String) {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        defaults.set([rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent],
                     forKey: "screenKey." + key)
        notifyChanged()
    }

    static func color(for key: String, fallback: NSColor) -> NSColor {
        guard let components = defaults.array(forKey: key) as? [Double], components.count == 4 else { return fallback }
        return NSColor(calibratedRed: components[0], green: components[1], blue: components[2], alpha: components[3])
    }

    static func toggleShortcut() -> (key: UInt32, modifiers: UInt32) {
        let saved = defaults.dictionary(forKey: "screenKey.toggleShortcut")
        return (saved?["key"] as? UInt32 ?? UInt32(kVK_ANSI_K),
                saved?["mods"] as? UInt32 ?? UInt32(controlKey | optionKey | cmdKey))
    }

    static func saveToggleShortcut(key: UInt32, modifiers: UInt32) {
        defaults.set(["key": key, "mods": modifiers], forKey: "screenKey.toggleShortcut")
        notifyChanged()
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
    private var heldKeys = [Int: String]()
    private var pressedModifierCodes = Set<Int>()
    private var stopped = false
    private var previousSecureInput = IsSecureEventInputEnabled()

    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { ScreenKeyPreferences.enabled }
    var permission: ScreenKeyPermission { ScreenKeyPermission.current }
    var isCapturing: Bool { tap.map(CFMachPortIsValid) ?? false }

    func start() {
        stopped = false
        shortcut.onToggle = { [weak self] in self?.toggle() }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload),
            name: ScreenKeyPreferences.changed, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(pauseForSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reload),
            name: NSWorkspace.didWakeNotification, object: nil)
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshPermissionState()
        }
        reload()
    }

    func stop() {
        stopped = true
        permissionTimer?.invalidate()
        permissionTimer = nil
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        shortcut.detach()
        removeTap()
        overlay.clear()
        clearTransientState()
    }

    func toggle() {
        ScreenKeyPreferences.setEnabled(!ScreenKeyPreferences.enabled)
    }

    @objc func reload() {
        guard !stopped else { return }
        shortcut.refresh()
        guard ScreenKeyPreferences.enabled else {
            removeTap()
            overlay.clear()
            clearTransientState()
            publishStatus()
            return
        }
        guard ScreenKeyPermission.current == .granted, !IsSecureEventInputEnabled() else {
            removeTap()
            overlay.clear()
            clearTransientState()
            publishStatus()
            return
        }
        guard installTap() else {
            overlay.clear()
            publishStatus()
            return
        }
        overlay.configure(ScreenKeyPreferences.appearance)
        if ScreenKeyPreferences.visualizer == .svelte { overlay.showSvelteIfNeeded() }
        publishStatus()
    }

    @objc private func pauseForSleep() {
        removeTap()
        overlay.clear()
        clearTransientState()
        publishStatus()
    }

    private func refreshPermissionState() {
        let current = ScreenKeyPermission.current
        let secure = IsSecureEventInputEnabled()
        if current != previousPermission || secure != previousSecureInput {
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
        guard ScreenKeyPreferences.enabled, ScreenKeyPermission.current == .granted else {
            removeTap()
            overlay.clear()
            clearTransientState()
            return
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard !IsSecureEventInputEnabled() else {
            removeTap()
            overlay.clear()
            clearTransientState()
            return
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        switch type {
        case .keyDown:
            let label = ScreenKeyKeyLabels.label(for: keyCode, flags: flags)
            if ScreenKeyPreferences.mode.includes(flags) {
                heldKeys[keyCode] = label
                overlay.keyDown(label, held: visibleHeldLabels, modifiers: modifierLabels(flags),
                                appearance: ScreenKeyPreferences.appearance)
            }
        case .keyUp:
            heldKeys.removeValue(forKey: keyCode)
            overlay.keyUp(held: visibleHeldLabels, modifiers: modifierLabels(flags),
                          appearance: ScreenKeyPreferences.appearance)
        case .flagsChanged:
            let keyLabel = ScreenKeyKeyLabels.modifier(for: keyCode)
            guard let keyLabel else { break }
            if pressedModifierCodes.contains(keyCode) {
                pressedModifierCodes.remove(keyCode)
                heldKeys.removeValue(forKey: keyCode)
            } else {
                pressedModifierCodes.insert(keyCode)
                if ScreenKeyPreferences.mode.includes(flags) { heldKeys[keyCode] = keyLabel }
            }
            if ScreenKeyPreferences.mode.includes(flags), pressedModifierCodes.contains(keyCode) {
                overlay.keyDown(keyLabel, held: visibleHeldLabels, modifiers: modifierLabels(flags),
                                appearance: ScreenKeyPreferences.appearance)
            } else {
                overlay.keyUp(held: visibleHeldLabels, modifiers: modifierLabels(flags),
                              appearance: ScreenKeyPreferences.appearance)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard ScreenKeyPreferences.mouseClicks else { break }
            let label = type == .leftMouseDown ? "鼠标左键" : (type == .rightMouseDown ? "鼠标右键" : "鼠标中键")
            overlay.mouseClick(label, modifiers: modifierLabels(flags), appearance: ScreenKeyPreferences.appearance)
        default:
            break
        }
    }

    private var visibleHeldLabels: [String] {
        heldKeys.keys.sorted {
            let firstIsModifier = ScreenKeyKeyLabels.modifier(for: $0) != nil
            let secondIsModifier = ScreenKeyKeyLabels.modifier(for: $1) != nil
            return firstIsModifier != secondIsModifier ? firstIsModifier : $0 < $1
        }.compactMap { heldKeys[$0] }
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
        heldKeys.removeAll(keepingCapacity: false)
        pressedModifierCodes.removeAll(keepingCapacity: false)
    }

    private func publishStatus() {
        onStatusChange?()
        NotificationCenter.default.post(name: ScreenKeyPreferences.statusChanged, object: self)
    }
}

enum ScreenKeyKeyLabels {
    static let shortcutKeys: [(UInt32, String)] = [
        0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,16,17,18,19,20,21,22,23,25,26,28,29,
        31,32,34,35,37,38,40,45,46
    ].map { code in
        (UInt32(code), label(for: code, flags: []).uppercased())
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

    static func label(for code: Int, flags: CGEventFlags) -> String {
        if let value = special[code] { return value }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return functionKey(code) ?? "按键"
        }
        let layout = unsafeBitCast(data, to: CFData.self)
        guard let bytes = CFDataGetBytePtr(layout) else {
            return functionKey(code) ?? "按键"
        }
        let pointer = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let shiftActive = flags.contains(.maskShift) || flags.contains(.maskAlphaShift)
        let modifiers = UInt32((shiftActive ? shiftKey : 0)
            | (flags.contains(.maskAlternate) ? optionKey : 0)) >> 8
        let status = UCKeyTranslate(pointer, UInt16(code), UInt16(kUCKeyActionDown), modifiers,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKeyState, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return functionKey(code) ?? "按键" }
        let value = String(utf16CodeUnits: characters, count: Int(length))
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { return functionKey(code) ?? "按键" }
        return value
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
        guard Self.installHandler() == noErr else { return }
        let shortcut = ScreenKeyPreferences.toggleShortcut()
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
