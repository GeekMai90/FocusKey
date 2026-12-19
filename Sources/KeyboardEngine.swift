/**
 * [INPUT]: 五项可选按键映射、系统 HID 映射和键盘事件
 * [OUTPUT]: 默认屏蔽三组诊断快捷键，按需处理 Hyper、Meh、单击 Esc、导航与显示桌面
 * [POS]: 菜单栏进程在主线程即时清理停用的按键状态，普通偏好变更复用稳定的 Hyper 映射，串行队列按请求顺序安装或撤回映射，不读取字符或保存按键历史
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import OSLog

enum KeyFeature: String, CaseIterable {
    case hyper, escape, meh, navigation, desktop
    var enabled: Bool { UserDefaults.standard.bool(forKey: "keyboard." + rawValue) }
    static let preferencesOnly = "preferencesOnly"
    static let changed = Notification.Name("com.geekmai.focuskey.keyboard.changed")
    static let status = Notification.Name("com.geekmai.focuskey.keyboard.status")
}

final class KeyboardEngine: NSObject {
    private struct FeatureMask: OptionSet {
        let rawValue: UInt8
        static let hyper = FeatureMask(rawValue: 1 << 0)
        static let escape = FeatureMask(rawValue: 1 << 1)
        static let meh = FeatureMask(rawValue: 1 << 2)
        static let desktop = FeatureMask(rawValue: 1 << 4)
        static let navigation = FeatureMask(rawValue: 1 << 3)
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var activeMask: CGEventMask = 0
    private var termination: DispatchSourceSignal?
    private let capsQueue = DispatchQueue(label: "com.geekmai.focuskey.caps", qos: .utility)
    private var reloadGeneration: UInt64 = 0
    private var mappingPending = false
    private var terminated = false
    private var features: FeatureMask = []
    private var capsDown: CGEventTimestamp?
    private var alone = false
    private var optionDown = false
    private enum Route { case block, arrow(Int, Bool), modified(CGEventFlags) }
    private var desktop = ShowDesktop<NSRunningApplication>()
    private var routes = [Int: Route]()
    private let meh: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
    private let hyper: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    func start() {
        // --- 更新应用收到 SIGTERM 时也走正常退出，撤回临时映射 ---
        signal(SIGTERM, SIG_IGN)
        let handler = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        handler.setEventHandler { NSApp.terminate(nil) }
        handler.resume()
        termination = handler
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reloadFromNotification),
            name: KeyFeature.changed, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reset),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reloadFromNotification),
            name: NSWorkspace.didWakeNotification, object: nil)
        reload(forceMapping: true)
    }

    @objc private func reset() {
        capsDown = nil
        optionDown = false
        alone = false
        routes.removeAll(keepingCapacity: true)
    }

    private func teardownTap() {
        reset()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        activeMask = 0
        desktop = .init()
        features = []
    }

    func stop() {
        terminated = true
        reloadGeneration &+= 1
        teardownTap()
        capsQueue.sync { CapsMapping.restore() }
    }

    @objc private func reloadFromNotification(_ note: Notification) {
        // 唤醒、旧版通知、权限变化和手动重试始终重新核对 HID。
        let preferencesOnly = note.name == KeyFeature.changed && note.object as? String == KeyFeature.preferencesOnly
        reload(forceMapping: !preferencesOnly)
    }

    func reload(forceMapping: Bool = true) {
        guard !terminated else { return }
        reloadGeneration &+= 1
        let generation = reloadGeneration
        var desired: FeatureMask = []
        if KeyFeature.hyper.enabled { desired.insert(.hyper) }
        if desired.contains(.hyper), KeyFeature.escape.enabled { desired.insert(.escape) }
        if KeyFeature.meh.enabled { desired.insert(.meh) }
        if KeyFeature.desktop.enabled { desired.insert(.desktop) }
        if KeyFeature.navigation.enabled { desired.insert(.navigation) }
        // 即使没有选择改键，也要拦截直接按下四个修饰键的诊断组合。
        let wantHyper = desired.contains(.hyper)
        let reuseHyper = wantHyper && features.contains(.hyper) && !forceMapping && !mappingPending
        var immediate = desired
        if !features.contains(.hyper) {
            immediate.subtract([.hyper, .escape])
        }
        guard apply(immediate) else { return }
        if reuseHyper {
            report("")
            return
        }

        // --- 关闭也要排队，等先前的安装结束后再由 restore 判断映射归属。 ---
        mappingPending = true
        capsQueue.async { [weak self] in
            var next = desired
            var problem = ""
            if wantHyper {
                if !CapsMapping.install() {
                    next.remove(.hyper)
                    next.remove(.escape)
                    problem = "Caps Lock 未启用，请检查系统改键冲突后重试"
                }
            } else {
                CapsMapping.restore()
                if CapsMapping.owned {
                    problem = "菜单键映射恢复失败，请重试"
                }
            }
            DispatchQueue.main.async {
                guard let self, !self.terminated, self.reloadGeneration == generation else { return }
                self.mappingPending = false
                if self.apply(next) { self.report(problem) }
            }
        }
    }

    // --- 即时配置与后台结果共用一条路径，停用时不等待 hidutil 返回。 ---
    private func apply(_ next: FeatureMask) -> Bool {
        guard AXIsProcessTrusted(), install(mask: Self.eventMask(for: next)) else {
            teardownTap()
            capsQueue.async { CapsMapping.restore() }
            report("按键映射未运行，请检查辅助功能授权后重试")
            return false
        }
        if !next.contains(.hyper) { capsDown = nil; alone = false }
        if !next.contains(.meh) { optionDown = false }
        if !next.contains(.desktop) { desktop = .init() }
        features = next
        return true
    }

    private func report(_ message: String) {
        DistributedNotificationCenter.default().postNotificationName(KeyFeature.status, object: message,
            userInfo: nil, deliverImmediately: true)
    }

    private static func eventMask(for features: FeatureMask) -> CGEventMask {
        var mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let escape = features.contains(.hyper) && features.contains(.escape)
        if features.contains(.meh) || escape {
            mask |= (1 << CGEventType.flagsChanged.rawValue)
        }
        if escape {
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
                | (1 << CGEventType.otherMouseDown.rawValue)
        }
        return mask
    }

    private func install(mask: CGEventMask) -> Bool {
        if let tap, CFMachPortIsValid(tap), activeMask == mask {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        self.tap = nil
        self.source = nil
        self.activeMask = 0
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { proxy, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<KeyboardEngine>.fromOpaque(context).takeUnretainedValue()
                return engine.filter(proxy, type, event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        self.tap = port
        self.source = source
        self.activeMask = mask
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
            if full && Self.isDiagnosticKey(key) {
                routes[key] = .block
            } else if full && features.contains(.desktop) && key == kVK_ANSI_Quote {
                routes[key] = .block
                // 应用切换离开事件回调执行，长按或事件流重置后的重复帧不触发。
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.features.contains(.desktop) else { return }
                        self.desktop.perform()
                    }
                }
            } else if full && features.contains(.navigation), let arrow = Self.arrowKey(for: key) {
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

    @inline(__always)
    private static func isDiagnosticKey(_ key: Int) -> Bool {
        key == kVK_ANSI_Comma || key == kVK_ANSI_Period || key == kVK_ANSI_Slash
    }

    @inline(__always)
    private static func arrowKey(for key: Int) -> Int? {
        switch key {
        case kVK_ANSI_H: return kVK_LeftArrow
        case kVK_ANSI_J: return kVK_DownArrow
        case kVK_ANSI_K: return kVK_UpArrow
        case kVK_ANSI_L, kVK_ANSI_Semicolon: return kVK_RightArrow
        default: return nil
        }
    }
}
