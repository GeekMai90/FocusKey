/**
 * [INPUT]: Hyper + 单引号触发时的前台应用和各屏幕普通窗口的所属进程
 * [OUTPUT]: 隐藏当前桌面的应用并复查遗漏，再次触发按实际窗口复查恢复结果并回到原前台
 * [POS]: 菜单栏进程仅在内存保留一轮应用实例，不读取窗口标题或内容
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

protocol DesktopApplication: AnyObject, Equatable {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func retryHide()
    func retryRestore()
    func unhide() -> Bool
    func activate(options: NSApplication.ActivationOptions) -> Bool
}

extension NSRunningApplication: DesktopApplication {
    func retryHide() {
        if !setHidden(true) { _ = hide() }
    }

    func retryRestore() {
        _ = setHidden(false)
        _ = unhide()
    }

    private func setHidden(_ hidden: Bool) -> Bool {
        let element = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        return AXUIElementSetAttributeValue(element, kAXHiddenAttribute as CFString,
                                            hidden ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }
}

final class DesktopToggle<App: DesktopApplication> {
    private var hidden: [App] = []
    private var previous: App?
    private var cycle = 0

    func confirmHidden(visible: [App]) {
        // 应用报告未隐藏时，原窗口也可能已经离开屏幕，仍需保留恢复目标。
        hidden.removeAll { $0.isTerminated || (!$0.isHidden && visible.contains($0)) }
        if let previous, !hidden.contains(previous) { self.previous = nil }
    }

    func toggle(apps: [App], front: App?, visibleApps: @escaping () -> [App]) {
        cycle &+= 1
        if !hidden.isEmpty {
            let targets = hidden
            let front = previous
            hidden.removeAll()
            previous = nil
            restore(targets, front: front, visibleApps: visibleApps)
            return
        }

        let visible = apps.filter { !$0.isTerminated && !$0.isHidden }
        hidden = visible.filter { $0 != front }
        if let front, visible.contains(front) {
            hidden.append(front)
            previous = front
        }
        guard !hidden.isEmpty else { return }
        // 先隐藏后面的窗口，最后隐藏前台。hide 的返回值不能代表最终窗口状态。
        for app in hidden { _ = app.hide() }

        // 前台退出后系统可能把后面的应用重新激活。只补处理本轮窗口，避免影响新打开的应用。
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, cycle] in
                guard let self, self.cycle == cycle else { return }
                let remaining = visibleApps()
                for app in self.hidden where !app.isTerminated && !app.isHidden && remaining.contains(app) {
                    app.retryHide()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, cycle] in
            guard let self, self.cycle == cycle else { return }
            self.confirmHidden(visible: visibleApps())
        }
    }

    private func restore(_ targets: [App], front: App?, visibleApps: @escaping () -> [App]) {
        // 快速连按时隐藏状态可能尚未回写，仍按请求顺序发送恢复。
        for app in targets where !app.isTerminated { _ = app.unhide() }
        if let front, !front.isTerminated { _ = front.activate(options: []) }

        // 有的应用会在解除隐藏动画结束后再次撤下窗口，两轮均检查完整名单。
        for (delay, activate) in [(0.18, false), (0.55, true)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, cycle] in
                guard let self, self.cycle == cycle else { return }
                let shown = visibleApps()
                let missing = targets.filter { !$0.isTerminated && !shown.contains($0) }
                guard !missing.isEmpty else { return }
                if !activate {
                    for app in missing { app.retryRestore() }
                } else {
                    self.activateMissing(missing.filter { $0 != front }, front: front)
                }
            }
        }
    }

    // 连续同步激活会被系统合并，给每个应用一次处理激活事件的机会。
    private func activateMissing(_ apps: [App], front: App?) {
        guard let app = apps.first else {
            if let front, !front.isTerminated { _ = front.activate(options: []) }
            return
        }
        if !app.isTerminated { _ = app.activate(options: []) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, cycle] in
            guard let self, self.cycle == cycle else { return }
            self.activateMissing(Array(apps.dropFirst()), front: front)
        }
    }
}

extension DesktopToggle where App == NSRunningApplication {
    static func windowOwners() -> [NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            return apps.filter { $0.activationPolicy == .regular }
        }
        let owners = Set(windows.compactMap { window -> pid_t? in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            return window[kCGWindowOwnerPID as String] as? pid_t
        })
        return apps.filter {
            $0 != .current && $0.activationPolicy != .prohibited && owners.contains($0.processIdentifier)
        }
    }

    func toggle() {
        let front = NSWorkspace.shared.frontmostApplication
        toggle(apps: Self.windowOwners(), front: front, visibleApps: Self.windowOwners)
    }
}
