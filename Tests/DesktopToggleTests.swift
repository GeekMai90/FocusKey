/**
 * [INPUT]: DesktopToggle 与模拟应用实例
 * [OUTPUT]: 校验多应用补隐藏和补恢复、快速切换、前台恢复、退出和重复切换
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
    var ignoresRestore = false
    var retries = 0
    func retryRestore() {
        retries += 1
        isHidden = false
    }
    func hide() -> Bool {
        precondition(!isHidden && !isTerminated)
        isHidden = canHide
        return false  // 模拟请求返回 false 但窗口已隐藏
    }
    func retryHide() { _ = hide() }
    func unhide() -> Bool {
        precondition(!isTerminated)
        restores += 1
        if !ignoresRestore { isHidden = false }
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
        desktop.confirmHidden(visible: [refused])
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
        // 三个应用中，后排应用的隐藏标记滞后，中间应用拒绝首次恢复。
        let group = [back, middle, active]
        let shown = { group.filter { !$0.isHidden && $0 != back } }
        desktop.toggle(apps: group, front: active, visibleApps: shown)
        back.isHidden = false
        desktop.confirmHidden(visible: shown())
        middle.ignoresRestore = true
        let count = back.restores
        desktop.toggle(apps: [], front: nil, visibleApps: shown)
        precondition(back.restores == count + 1 && middle.isHidden)
        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        precondition(!middle.isHidden && middle.retries == 1 && middle.activations == 0)
        precondition(back.retries == 1 && back.activations == 1 && active.retries == 0)
        // 恢复后立刻重新隐藏，旧的恢复回调不应把窗口拉回来。
        middle.ignoresRestore = false
        desktop.toggle(apps: group, front: active, visibleApps: shown)
        desktop.toggle(apps: [], front: nil, visibleApps: shown)
        desktop.toggle(apps: group, front: active, visibleApps: shown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        precondition(group.allSatisfy { $0.isHidden } && back.retries == 1)
        // 首次检查时已出现、动画结束后才消失的窗口也应参与第二轮检查。
        var late = false
        let before = middle.activations
        desktop.toggle(apps: [], front: nil, visibleApps: { late ? [active, back] : group })
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        late = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        precondition(middle.activations == before + 1)
        print("DesktopToggle tests passed")
    }
}
