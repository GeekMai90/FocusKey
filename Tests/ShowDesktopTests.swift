/**
 * [INPUT]: ShowDesktop 与模拟应用实例
 * [OUTPUT]: 校验多应用隐藏、后台补隐藏与主线程回退、快速连按和按需重新打开
 * [POS]: 隔离测试，等待异步回调完成，不操作真实应用
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

private final class App: DesktopApplication {
    static func == (lhs: App, rhs: App) -> Bool { lhs === rhs }
    var isTerminated = false
    var isHidden = false
    var attempts = 0
    var canHide = true
    var retryStarted: DispatchSemaphore?
    var resumeRetry: DispatchSemaphore?
    func hide() -> Bool {
        precondition(Thread.isMainThread && !isTerminated && !isHidden)
        attempts += 1
        isHidden = canHide
        return false
    }
    func retryHide() -> Bool {
        precondition(!Thread.isMainThread)
        retryStarted?.signal()
        if let resumeRetry { precondition(resumeRetry.wait(timeout: .now() + 2) == .success) }
        return false
    }
}

@main
enum ShowDesktopTests {
    // CI 上后台任务和主队列回退可能跨过固定等待窗口，等待结果时继续处理主队列。
    private static func waitUntil(_ message: String, _ ready: () -> Bool) {
        let deadline = DispatchTime.now() + 5
        while !ready() {
            precondition(DispatchTime.now() < deadline, message)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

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
        waitUntil("后台补隐藏未完成") { middle.isHidden }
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
        // 模拟辅助功能响应缓慢。下一次按键或停用后，旧请求失败不应再隐藏窗口。
        for disable in [false, true] {
            let slow = App()
            slow.canHide = false
            let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
            slow.retryStarted = started
            slow.resumeRetry = resume
            var command: ShowDesktop<App>? = ShowDesktop()
            command?.perform(apps: [slow], front: slow, visibleApps: { [slow] })
            waitUntil("后台重试未启动") { started.wait(timeout: .now()) == .success }
            if disable { command = nil }
            else { command?.perform(apps: [], front: nil, visibleApps: { [] }) }
            resume.signal()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            precondition(slow.attempts == 1)
        }
        print("ShowDesktop tests passed")
    }
}
