/**
 * [INPUT]: 四项可选键盘增强、系统 HID 映射和键盘事件
 * [OUTPUT]: 默认屏蔽三组诊断快捷键，按需处理 Hyper、Meh、单击 Esc 和导航
 * [POS]: 仅菜单栏进程持有事件过滤器，按物理键配对释放，不读取字符或保存按键历史
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import OSLog

enum KeyFeature: String, CaseIterable {
    case hyper, escape, meh, navigation
    var enabled: Bool { UserDefaults.standard.bool(forKey: "keyboard." + rawValue) }
    static let changed = Notification.Name("com.geekmai.focuskey.keyboard.changed")
    static let status = Notification.Name("com.geekmai.focuskey.keyboard.status")
}

final class KeyboardEngine: NSObject {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var termination: DispatchSourceSignal?
    private var features = Set<KeyFeature>()
    private var capsDown: CGEventTimestamp?
    private var alone = false
    private var optionDown = false
    private enum Route { case block, arrow(Int, Bool), modified(CGEventFlags) }
    private var routes = [Int: Route]()
    private let meh: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
    private var hyper: CGEventFlags { meh.union(.maskCommand) }

    func start() {
        // --- 更新应用收到 SIGTERM 时也走正常退出，撤回临时映射 ---
        signal(SIGTERM, SIG_IGN)
        let handler = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        handler.setEventHandler { NSApp.terminate(nil) }
        handler.resume()
        termination = handler
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload),
            name: KeyFeature.changed, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reset),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reload),
            name: NSWorkspace.didWakeNotification, object: nil)
        reload()
    }

    @objc private func reset() {
        capsDown = nil
        optionDown = false
        alone = false
        routes.removeAll()
    }

    func stop() {
        reset()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        features.removeAll()
        CapsMapping.restore()
    }

    @objc func reload() {
        UserDefaults.standard.synchronize()
        var next = Set(KeyFeature.allCases.filter { $0.enabled })
        if !next.contains(.hyper) { next.remove(.escape) }
        // 即使没有选择改键，也要拦截直接按下四个修饰键的诊断组合。
        guard AXIsProcessTrusted(), install() else {
            stop()
            report("键盘增强未运行，请检查辅助功能授权后重试")
            return
        }
        if !next.contains(.hyper) { CapsMapping.restore() }
        var problem = ""
        if next.contains(.hyper) && !CapsMapping.install() {
            next.remove(.hyper)
            next.remove(.escape)
            problem = "Caps Lock 未启用，请检查系统改键冲突后重试"
        } else if !next.contains(.hyper) && CapsMapping.owned {
            problem = "菜单键映射恢复失败，请重试"
        }
        if !next.contains(.hyper) { capsDown = nil; alone = false }
        if !next.contains(.meh) { optionDown = false }
        features = next
        report(problem)
    }

    private func report(_ message: String) {
        DistributedNotificationCenter.default().postNotificationName(KeyFeature.status, object: message,
            userInfo: nil, deliverImmediately: true)
    }

    private func install() -> Bool {
        if let tap, CFMachPortIsValid(tap) {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { proxy, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<KeyboardEngine>.fromOpaque(context).takeUnretainedValue()
                return engine.filter(proxy, type, event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        let enabled = CGEvent.tapIsEnabled(tap: port)
        Logger(subsystem: "com.geekmai.focuskey", category: "Keyboard")
            .notice("Diagnostic shortcut filter enabled=\(enabled)")
        return enabled
    }

    // --- 原始事件就地变换。先释放修饰键时仍按按下时的方向键配对。 ---
    private func filter(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else {
            alone = false
            return true
        }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if features.contains(.hyper), key == kVK_ContextualMenu, type != .flagsChanged {
            if type == .keyDown {
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return false }
                capsDown = event.timestamp
                alone = event.flags.intersection(hyper).isEmpty && !optionDown
            } else {
                guard let start = capsDown else { return false }
                capsDown = nil
                if features.contains(.escape), alone, event.timestamp &- start < 1_000_000_000,
                   let down = event.copy() {
                    down.type = .keyDown
                    down.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Escape))
                    down.flags = []
                    down.tapPostEvent(proxy)
                    event.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Escape))
                    event.flags = []
                    return true
                }
            }
            return false
        }
        if type != .keyUp { alone = false }
        if features.contains(.meh), type == .flagsChanged, key == kVK_RightOption {
            optionDown = event.flags.rawValue & 0x40 != 0 // NX_DEVICERALTKEYMASK
        }
        var extra: CGEventFlags = []
        if capsDown != nil { extra = hyper }
        if optionDown { extra.formUnion(meh) }
        if type == .flagsChanged {
            // Caps 只修饰组合键，不能把它的状态留在无关修饰键的抬起事件里。
            if optionDown { event.flags.formUnion(meh) }
            return true
        }
        if type == .keyDown && (routes[key] == nil || event.getIntegerValueField(.keyboardEventAutorepeat) == 0) {
            routes[key] = nil
            let full = event.flags.union(extra).isSuperset(of: hyper)
            if full && [kVK_ANSI_Comma,kVK_ANSI_Period,kVK_ANSI_Slash].contains(key) {
                routes[key] = .block
            } else if full && features.contains(.navigation), let arrow = Self.arrows[key] {
                routes[key] = .arrow(arrow, key == kVK_ANSI_Semicolon)
            } else if !extra.isEmpty {
                routes[key] = .modified(extra)
            }
        }
        guard let route = routes[key] else { return true }
        if type == .keyUp { routes[key] = nil }
        switch route {
        case .block: return false
        case let .modified(flags): event.flags.formUnion(flags.intersection(extra))
        case let .arrow(code, command):
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
            event.flags = command ? [.maskCommand, .maskNumericPad, .maskSecondaryFn] : [.maskNumericPad, .maskSecondaryFn]
        }
        return true
    }

    private static let arrows = [kVK_ANSI_H:kVK_LeftArrow, kVK_ANSI_J:kVK_DownArrow,
        kVK_ANSI_K:kVK_UpArrow, kVK_ANSI_L:kVK_RightArrow, kVK_ANSI_Semicolon:kVK_RightArrow]
}
