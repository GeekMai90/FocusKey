/**
 * [INPUT]: Hyper + 单引号触发时的前台应用和各屏幕普通窗口的所属进程
 * [OUTPUT]: 隐藏当前桌面的应用并复查遗漏，再次触发恢复本轮应用和原前台
 * [POS]: 菜单栏进程仅在内存保留一轮应用实例，不读取窗口标题或内容
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

protocol DesktopApplication: AnyObject, Equatable {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func retryHide()
    func unhide() -> Bool
    func activate(options: NSApplication.ActivationOptions) -> Bool
}

extension NSRunningApplication: DesktopApplication {
    func retryHide() {
        let element = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        if AXUIElementSetAttributeValue(element, kAXHiddenAttribute as CFString, kCFBooleanTrue) != .success {
            _ = hide()
        }
    }
}

final class DesktopToggle<App: DesktopApplication> {
    private var hidden: [App] = []
    private var previous: App?
    private var cycle = 0

    func confirmHidden() {
        hidden.removeAll { $0.isTerminated || !$0.isHidden }
        if let previous, !hidden.contains(previous) { self.previous = nil }
    }

    func toggle(apps: [App], front: App?, visibleApps: @escaping () -> [App]) {
        cycle &+= 1
        if !hidden.isEmpty {
            // 快速连按时隐藏状态可能尚未回写，仍按请求顺序发送恢复。
            for app in hidden where !app.isTerminated {
                _ = app.unhide()
            }
            if let previous, !previous.isTerminated {
                _ = previous.activate(options: [])
            }
            hidden.removeAll()
            previous = nil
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
            self.confirmHidden()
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
