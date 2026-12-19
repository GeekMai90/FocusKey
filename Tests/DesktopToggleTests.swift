/**
 * [INPUT]: DesktopToggle 与模拟应用实例
 * [OUTPUT]: 校验隐藏范围、前台恢复、退出和重复切换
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
        desktop.toggle(apps: [front, other, quit, hidden, refused], front: front)
        precondition(front.isHidden && other.isHidden && quit.isHidden && !refused.isHidden)
        desktop.confirmHidden()
        quit.isTerminated = true
        refused.isHidden = true
        let newApp = App()
        desktop.toggle(apps: [newApp], front: newApp)
        precondition(front.activations == 1 && front.restores == 1 && other.restores == 1)
        precondition(hidden.isHidden && refused.isHidden && !newApp.isHidden && quit.restores == 0)
        desktop.toggle(apps: [front, newApp], front: front)
        front.isTerminated = true
        desktop.toggle(apps: [newApp], front: nil)
        precondition(newApp.restores == 1 && front.activations == 1)
        print("DesktopToggle tests passed")
    }
}
