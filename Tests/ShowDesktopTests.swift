/**
 * [INPUT]: ShowDesktop 与模拟应用实例
 * [OUTPUT]: 校验多应用隐藏、复查遗漏、快速连按和按需重新打开
 * [POS]: 隔离测试，不操作真实应用
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

private final class App: DesktopApplication {
    static func == (lhs: App, rhs: App) -> Bool { lhs === rhs }
    var isTerminated = false
    var isHidden = false
    var attempts = 0
    var canHide = true
    func hide() -> Bool {
        precondition(!isTerminated && !isHidden)
        attempts += 1
        isHidden = canHide
        return false
    }
    func retryHide() { _ = hide() }
}

@main
enum ShowDesktopTests {
    static func main() {
        let desktop = ShowDesktop<App>()
        let back = App(), middle = App(), front = App(), original = App(), quit = App()
        original.isHidden = true
        middle.canHide = false
        quit.canHide = false
        let group = [front, back, middle, original, quit]
        let shown = { group.filter { !$0.isHidden && !$0.isTerminated } }
        desktop.perform(apps: group, front: front, visibleApps: shown)
        precondition(back.isHidden && front.isHidden && !middle.isHidden)
        quit.isTerminated = true
        middle.canHide = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        precondition(shown().isEmpty && middle.attempts == 2 && original.attempts == 0)
        // 第一次复查后手动打开的应用不能被第二次复查重新隐藏。
        back.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        precondition(shown() == [back])
        desktop.perform(apps: shown(), front: back, visibleApps: shown)
        desktop.perform(apps: shown(), front: nil, visibleApps: shown)
        precondition(shown().isEmpty && back.attempts == 2 && front.attempts == 1)
        middle.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        precondition(shown() == [middle])
        desktop.perform(apps: shown(), front: middle, visibleApps: shown)
        precondition(shown().isEmpty && middle.attempts == 3)
        print("ShowDesktop tests passed")
    }
}
