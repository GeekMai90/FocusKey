/**
 * [INPUT]: ChatApp 应用标识与默认组合键、Carbon 热键事件和设置窗口的本地按键事件
 * [OUTPUT]: 按应用保存热键，回调通知设置行刷新与应用切换
 * [POS]: 按应用保存组合，进程交接时先移除 Carbon 回调，避免悬空指针与重复注册
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon

final class Shortcut {
    var changed: (() -> Void)?
    var label: String

    private static func defaultKey(for app: ChatApp) -> (code: Int, label: String) {
        switch app {
        case .chatGPT: return (kVK_ANSI_J, "⌃⌥⌘J")
        case .doubao: return (kVK_ANSI_G, "⌃⌥⌘G")
        case .weChat: return (kVK_ANSI_W, "⌃⌥⌘W")
        }
    }
    var recording = false { didSet { if oldValue != recording { changed?() } } }
    var error = "" { didSet { changed?() } }
    private static weak var recorder: Shortcut?
    var trigger: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var monitor: Any?
    private var current: UInt32 = 0

    private(set) var enabled = false
    private let storage: String
    private var key: UInt32
    private var mods: UInt32

    init(_ target: ChatApp) {
        let bundle = target.rawValue
        storage = "shortcut." + bundle
        let defaults = UserDefaults.standard
        let saved = defaults.dictionary(forKey: storage) ??
            (target == .chatGPT ? defaults.dictionary(forKey: "binding") : nil)
        let initial = Self.defaultKey(for: target)
        key = saved?["key"] as? UInt32 ?? UInt32(initial.code)
        mods = saved?["mods"] as? UInt32 ?? UInt32(controlKey | optionKey | cmdKey)
        label = saved?["label"] as? String ?? initial.label
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x464B4559, owner.enabled, id.id == owner.current
            else { return OSStatus(eventNotHandledErr) }
            if let recorder = Shortcut.recorder {
                recorder.stop()
                if recorder !== owner { recorder.error = "该快捷键已被其他应用使用" }
            } else {
                owner.trigger()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { error = "快捷键服务启动失败（\(status)）"; return }
        if saved?["enabled"] as? Bool ?? true {
            bind(key, mods, label, persist: false)
        }
    }

    func detach() {
        stop()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    private func save() {
        defer { changed?() }
        UserDefaults.standard.set(["key":key, "mods":mods, "label":label, "enabled":enabled], forKey:storage)
    }

    func setEnabled(_ value: Bool) {
        stop()
        guard value != enabled, handler != nil else { return }
        if value {
            bind(key, mods, label)
        } else {
            if let hotKey, UnregisterEventHotKey(hotKey) != noErr {
                error = "快捷键未能释放，请重试"
                return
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
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = next
        current = id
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
                  key.range(of: "^[A-Z0-9]$", options: .regularExpression) != nil else {
                self.error = "请按 ⌃、⌥ 或 ⌘ 加字母或数字，可叠加 ⇧"
                return nil
            }
            self.stop()
            let code = UInt32(event.keyCode)
            let modifiers = UInt32(active.reduce(0) { $0 | $1.1 })
            let name = active.map { $0.2 }.joined() + key
            if self.enabled {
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
