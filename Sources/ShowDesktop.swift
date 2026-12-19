/**
 * [INPUT]: Hyper + 单引号触发时的前台应用和各屏幕普通窗口的所属进程
 * [OUTPUT]: 单向隐藏当前可见应用，短暂复查遗漏，不恢复或激活应用
 * [POS]: 主线程核对窗口，后台执行有超时的辅助功能补隐藏，不读取窗口标题或内容，不保留恢复名单
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

protocol DesktopApplication: AnyObject, Equatable {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func retryHide() -> Bool
}

extension NSRunningApplication: DesktopApplication {
    func retryHide() -> Bool {
        let element = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        return AXUIElementSetAttributeValue(element, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
    }
}

final class ShowDesktop<App: DesktopApplication> {
    // 每次按键更换令牌。停用或新一轮触发后，尚未开始的旧任务不再执行。
    private final class Cycle {}
    private var cycle = Cycle()
    private static var retryQueue: DispatchQueue { .global(qos: .userInitiated) }

    func perform(apps: [App], front: App?, visibleApps: @escaping () -> [App]) {
        cycle = Cycle()
        let visible = apps.filter { !$0.isTerminated && !$0.isHidden }
        guard !visible.isEmpty else { return }

        // 最后隐藏前台，减少系统在其他窗口间自动切换。
        for app in visible where app != front { _ = app.hide() }
        if let front, visible.contains(front) { _ = front.hide() }

        // hide() 的返回值不能代表最终状态。已确认消失的窗口不再处理，方便用户随时重新打开。
        var pending = visible
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak cycle] in
                guard cycle != nil, !pending.isEmpty else { return }
                let remaining = visibleApps()
                pending.removeAll { $0.isTerminated || $0.isHidden || !remaining.contains($0) }
                for app in pending {
                    Self.retryQueue.async { [weak cycle] in
                        guard cycle != nil, !app.isTerminated, !app.isHidden, !app.retryHide() else { return }
                        DispatchQueue.main.async { [weak cycle] in
                            guard cycle != nil, !app.isTerminated, !app.isHidden else { return }
                            _ = app.hide()
                        }
                    }
                }
            }
        }
    }
}

extension ShowDesktop where App == NSRunningApplication {
    static func windowOwners() -> [NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [NSDictionary] else {
            return apps.filter { $0.activationPolicy == .regular }
        }
        let owners = Set(windows.compactMap { window -> pid_t? in
            guard window[kCGWindowLayer] as? Int == 0,
                  (window[kCGWindowAlpha] as? Double ?? 1) > 0 else { return nil }
            return window[kCGWindowOwnerPID] as? pid_t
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
