/**
 * [INPUT]: AppKit 矢量绘制与菜单栏模板着色
 * [OUTPUT]: FocusMark.image，18 点的聚焦光标图标
 * [POS]: 仅绘制菜单栏标记，交互由 Delegate 管理
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

enum FocusMark {
    static let image: NSImage = {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let mark = NSBezierPath()
            mark.lineWidth = 1.65
            mark.lineCapStyle = .round
            // 四个圆角共用同一条轮廓，中心留给文字插入符。
            for x: CGFloat in [-1, 1] {
                for y: CGFloat in [-1, 1] {
                    func point(_ a: CGFloat, _ b: CGFloat) -> NSPoint {
                        NSPoint(x: 9 + x * a, y: 9 + y * b)
                    }
                    mark.move(to: point(4, 7))
                    mark.line(to: point(5, 7))
                    mark.curve(to: point(7, 5), controlPoint1: point(6.15, 7), controlPoint2: point(7, 6.15))
                    mark.line(to: point(7, 3.5))
                    mark.move(to: point(0, 3.5))
                    mark.curve(to: point(2, 4.75), controlPoint1: point(0.25, 4.3), controlPoint2: point(1, 4.75))
                }
            }
            mark.move(to: NSPoint(x: 9, y: 5.5))
            mark.line(to: NSPoint(x: 9, y: 12.5))
            mark.stroke()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "FocusKey"
        return icon
    }()
}
