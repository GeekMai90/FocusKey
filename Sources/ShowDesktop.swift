/**
 * [INPUT]: Hyper + 单引号触发时的前台应用和各屏幕普通窗口的所属进程
 * [OUTPUT]: 单向隐藏当前可见应用，短暂复查遗漏，不恢复或激活应用
 * [POS]: 菜单栏进程按次处理，不读取窗口标题或内容，不保留恢复名单
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

protocol DesktopApplication: AnyObject, Equatable {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func retryHide()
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

final class ShowDesktop<App: DesktopApplication> {
    private var cycle = 0

    func perform(apps: [App], front: App?, visibleApps: @escaping () -> [App]) {
        cycle &+= 1
        let visible = apps.filter { !$0.isTerminated && !$0.isHidden }
        guard !visible.isEmpty else { return }

        // 最后隐藏前台，减少系统在其他窗口间自动切换。
        for app in visible where app != front { _ = app.hide() }
        if let front, visible.contains(front) { _ = front.hide() }

        // hide() 的返回值不能代表最终状态。已确认消失的窗口不再处理，方便用户随时重新打开。
        var pending = visible
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, cycle] in
                guard let self, self.cycle == cycle, !pending.isEmpty else { return }
                let remaining = visibleApps()
                pending.removeAll { $0.isTerminated || $0.isHidden || !remaining.contains($0) }
                for app in pending { app.retryHide() }
            }
        }
    }
}

extension ShowDesktop where App == NSRunningApplication {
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

    func perform() {
        let front = NSWorkspace.shared.frontmostApplication
        perform(apps: Self.windowOwners(), front: front, visibleApps: Self.windowOwners)
    }
}
