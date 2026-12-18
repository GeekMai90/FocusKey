/**
 * [INPUT]: 应用 bundle ID、已有绑定、Carbon 热键事件和设置窗口的本地按键事件
 * [OUTPUT]: 首次录制后启用，移除应用时释放热键并清除绑定
 * [POS]: 按应用保存组合，共享单个 Carbon 回调，进程交接或对象释放时注销热键
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon

final class Shortcut {
    private final class WeakShortcut {
        weak var value: Shortcut?
        init(_ value: Shortcut) { self.value = value }
    }

    var changed: (() -> Void)?
    var label: String

    var recording = false { didSet { if oldValue != recording { changed?() } } }
    var error = "" { didSet { changed?() } }
    private static weak var recorder: Shortcut?
    private static var sharedHandler: EventHandlerRef?
    private static var active = [UInt32: WeakShortcut]()
    var trigger: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var serviceReady = false
    private var monitor: Any?
    private var current: UInt32 = 0

    private(set) var enabled = false
    private let storage: String
    private var key: UInt32
    private var mods: UInt32

    private static func ensureHandler() -> OSStatus {
        if sharedHandler != nil { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x464B4559,
                  let owner = Shortcut.active[id.id]?.value, owner.enabled, id.id == owner.current
            else { return OSStatus(eventNotHandledErr) }
            if let recorder = Shortcut.recorder {
                recorder.stop()
                if recorder !== owner { recorder.error = "该快捷键已被其他应用使用" }
            } else {
                owner.trigger()
            }
            return noErr
        }, 1, &spec, nil, &sharedHandler)
    }

    init(id bundle: String) {
        storage = "shortcut." + bundle
        let defaults = UserDefaults.standard
        let saved = defaults.dictionary(forKey: storage)
        key = saved?["key"] as? UInt32 ?? 0
        mods = saved?["mods"] as? UInt32 ?? 0
        label = saved?["label"] as? String ?? ""
        let status = Self.ensureHandler()
        guard status == noErr else { error = "快捷键服务启动失败（\(status)）"; return }
        serviceReady = true
        if !label.isEmpty, saved?["enabled"] as? Bool ?? true {
            bind(key, mods, label, persist: false)
        }
    }

    deinit {
        detach()
    }

    func detach() {
        stop()
        if current != 0, Self.active[current]?.value === self {
            Self.active.removeValue(forKey: current)
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        current = 0
        enabled = false
        serviceReady = false
    }

    func remove() {
        detach()
        UserDefaults.standard.removeObject(forKey: storage)
    }

    private func save() {
        defer { changed?() }
        UserDefaults.standard.set(["key":key, "mods":mods, "label":label, "enabled":enabled], forKey:storage)
    }

    func setEnabled(_ value: Bool) {
        stop()
        guard value != enabled, serviceReady else { return }
        if value {
            guard !label.isEmpty else { return }
            bind(key, mods, label)
        } else {
            if let hotKey, UnregisterEventHotKey(hotKey) != noErr {
                error = "快捷键未能释放，请重试"
                return
            }
            if current != 0, Self.active[current]?.value === self {
                Self.active.removeValue(forKey: current)
            }
            hotKey = nil
            current = 0
            enabled = false
            error = ""
            save()
        }
    }

    private func bind(_ key: UInt32, _ mods: UInt32, _ name: String, persist: Bool = true) {
        let id = (mods << 8) | key
        if current == id { error = ""; return }
        var next: EventHotKeyRef?
        let result = RegisterEventHotKey(key, mods, EventHotKeyID(signature: 0x464B4559, id: id),
                                         GetApplicationEventTarget(), 0, &next)
        guard result == noErr else {
            error = "\(name) 无法注册，请换一个组合（\(result)）"
            return
        }
        if current != 0, Self.active[current]?.value === self {
            Self.active.removeValue(forKey: current)
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = next
        current = id
        Self.active[id] = WeakShortcut(self)
        label = name
        error = ""
        self.key = key
        self.mods = mods
        enabled = true
        if persist { save() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if Self.recorder === self { Self.recorder = nil }
        monitor = nil
        recording = false
    }

    @inline(__always)
    private static func isValidKey(_ key: String) -> Bool {
        guard key.utf8.count == 1, let byte = key.utf8.first else { return false }
        return (65...90).contains(byte) || (48...57).contains(byte)
    }

    func record() {
        if recording { stop(); return }
        Self.recorder = self
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.stop(); return nil }
            let flags = event.modifierFlags
            let mods: [(NSEvent.ModifierFlags, Int, String)] = [
                (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
                (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
            let active = mods.filter { flags.contains($0.0) }
            guard !flags.intersection([.control,.option,.command]).isEmpty,
                  let key = event.characters(byApplyingModifiers: [])?.uppercased(),
                  Self.isValidKey(key) else {
                self.error = "请按 ⌃、⌥ 或 ⌘ 加字母或数字，可叠加 ⇧"
                return nil
            }
            self.stop()
            let code = UInt32(event.keyCode)
            let modifiers = UInt32(active.reduce(0) { $0 | $1.1 })
            let name = active.map { $0.2 }.joined() + key
            if self.enabled || self.label.isEmpty {
                self.bind(code, modifiers, name)
            } else {
                self.key = code
                self.mods = modifiers
                self.label = name
                self.error = ""
                self.save()
            }
            return nil
        }
    }
}
