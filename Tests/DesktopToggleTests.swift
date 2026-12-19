/**
 * [INPUT]: DesktopToggle 与模拟应用实例
 * [OUTPUT]: 校验多应用补隐藏、快速切换、前台恢复、退出和重复切换
 * [POS]: 隔离测试，不操作真实应用
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

private final class App: DesktopApplication {
    static func == (lhs: App, rhs: App) -> Bool { lhs === rhs }
    var isTerminated = false
    var isHidden = false
    var canHide = true
    var activations = 0
    var restores = 0
    func hide() -> Bool {
        precondition(!isHidden && !isTerminated)
        isHidden = canHide
        return false  // 模拟请求返回 false 但窗口已隐藏
    }
    func retryHide() { _ = hide() }
    func unhide() -> Bool {
        precondition(!isTerminated)
        restores += 1
        isHidden = false
        return true
    }
    func activate(options: NSApplication.ActivationOptions) -> Bool {
        precondition(!isTerminated && !isHidden)
        activations += 1
        return true
    }
}

@main
enum DesktopToggleTests {
    static func main() {
        let desktop = DesktopToggle<App>()
        let front = App(), other = App(), quit = App(), hidden = App(), refused = App()
        hidden.isHidden = true
        refused.canHide = false
        desktop.toggle(apps: [front, other, quit, hidden, refused], front: front, visibleApps: { [] })
        precondition(front.isHidden && other.isHidden && quit.isHidden && !refused.isHidden)
        desktop.confirmHidden()
        quit.isTerminated = true
        refused.isHidden = true
        let newApp = App()
        desktop.toggle(apps: [newApp], front: newApp, visibleApps: { [] })
        precondition(front.activations == 1 && front.restores == 1 && other.restores == 1)
        precondition(hidden.isHidden && refused.isHidden && !newApp.isHidden && quit.restores == 0)
        desktop.toggle(apps: [front, newApp], front: front, visibleApps: { [] })
        front.isTerminated = true
        desktop.toggle(apps: [newApp], front: nil, visibleApps: { [] })
        precondition(newApp.restores == 1 && front.activations == 1)
        // 模拟被重新激活的后排应用、首轮拒绝隐藏的窗口以及随后新开的应用。
        let back = App(), middle = App(), active = App(), later = App()
        middle.canHide = false
        let windows = { [back, middle, active, later] }
        desktop.toggle(apps: [active, middle, back], front: active, visibleApps: windows)
        back.isHidden = false
        middle.canHide = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        precondition(back.isHidden && middle.isHidden && active.isHidden && !later.isHidden)
        desktop.toggle(apps: [later], front: later, visibleApps: windows)
        precondition(!back.isHidden && !middle.isHidden && !active.isHidden && active.activations == 1)
        desktop.toggle(apps: [active, back], front: active, visibleApps: windows)
        desktop.toggle(apps: [], front: nil, visibleApps: windows)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        precondition(!back.isHidden && !active.isHidden)
        print("DesktopToggle tests passed")
    }
}
