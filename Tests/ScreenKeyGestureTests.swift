/**
 * [INPUT]: 屏幕按键显示的开启手势过滤器与模拟事件参数
 * [OUTPUT]: 验证两种松键顺序、长按重复和新输入即时通过
 * [POS]: 纯状态测试，不监听、不合成系统事件
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon

@main
enum ScreenKeyGestureTests {
    static func main() {
        let key = kVK_ANSI_K
        var gesture = ScreenKeyOpeningGesture(key: key)
        func suppress(_ type: CGEventType, _ code: Int, _ flags: CGEventFlags = [], repeatKey: Bool = false) -> Bool {
            gesture.suppress(type, keyCode: code, flags: flags, repeating: repeatKey)
        }
        precondition(suppress(.keyUp, key, [.maskCommand, .maskControl, .maskAlternate]))
        precondition(suppress(.flagsChanged, kVK_Control, [.maskCommand, .maskAlternate]))
        precondition(suppress(.flagsChanged, kVK_Option, [.maskCommand]))
        precondition(suppress(.flagsChanged, kVK_Command))
        precondition(!suppress(.flagsChanged, kVK_Command, [.maskCommand]))
        precondition(!suppress(.keyDown, key, [.maskCommand]))
        precondition(!suppress(.keyUp, key))

        gesture = ScreenKeyOpeningGesture(key: key)
        precondition(suppress(.flagsChanged, kVK_Command))
        precondition(suppress(.keyDown, key, repeatKey: true))
        precondition(suppress(.keyUp, key))
        precondition(!suppress(.keyDown, key))
        gesture = ScreenKeyOpeningGesture(key: key)
        precondition(!suppress(.keyDown, kVK_ANSI_A, [.maskCommand]))
        gesture = ScreenKeyOpeningGesture(key: key)
        precondition(!suppress(.leftMouseDown, 0))
        print("ScreenKeyGesture tests passed")
    }
}
