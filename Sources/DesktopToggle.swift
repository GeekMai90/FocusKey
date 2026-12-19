/**
 * [INPUT]: Hyper + 单引号触发时的运行应用和前台应用
 * [OUTPUT]: 隐藏可见应用，再次触发时恢复本轮应用并尝试激活原前台
 * [POS]: 菜单栏进程仅在内存保留一轮应用实例，不按 bundle ID 重启应用
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

protocol DesktopApplication: AnyObject, Equatable {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func unhide() -> Bool
    func activate(options: NSApplication.ActivationOptions) -> Bool
}

extension NSRunningApplication: DesktopApplication {}

final class DesktopToggle<App: DesktopApplication> {
    private var hidden: [App] = []
    private var previous: App?
    private var cycle = 0

    func confirmHidden() {
        hidden.removeAll { $0.isTerminated || !$0.isHidden }
        if let previous, !hidden.contains(previous) { self.previous = nil }
    }

    func toggle(apps: [App], front: App?) {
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

        // 最后隐藏前台，减少系统在其他窗口间自动切换。
        let visible = apps.filter { !$0.isTerminated && !$0.isHidden }
        hidden = visible.filter { $0 != front }
        if let front, visible.contains(front) {
            hidden.append(front)
            previous = front
        }
        // 部分系统上 hide() 返回 false 后窗口仍会异步隐藏，以实际状态为准。
        for app in hidden { _ = app.hide() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, cycle] in
            guard let self, self.cycle == cycle else { return }
            self.confirmHidden()
        }
    }
}

extension DesktopToggle where App == NSRunningApplication {
    func toggle() {
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication
        let apps = workspace.runningApplications.filter { app in
            // 设置窗口是独立的 accessory 进程，其他菜单栏工具和系统服务不参与。
            app.activationPolicy == .regular ||
                (app != .current && app.bundleIdentifier == Bundle.main.bundleIdentifier && app.bundleIdentifier != nil)
        }
        toggle(apps: apps, front: front)
    }
}
