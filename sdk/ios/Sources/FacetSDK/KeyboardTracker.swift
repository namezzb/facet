#if canImport(UIKit)
import UIKit

/// 软键盘视觉占位:iOS 键盘由输入法进程远程渲染,应用内截图拿不到它;键盘可见时在其
/// frame(由 WebSocketServer.keyboardFrameInScreen() 扫描键盘窗口同步得到)画纯色占位块
/// + 文字(不画键格,避免 vision model 误判可点键)。
enum KeyboardOverlay {
    /// 在当前 UIGraphics 上下文(points 空间,与 UIScreen.main.bounds 一致)的 rect 内绘制。
    static func drawPlaceholder(in rect: CGRect) {
        guard rect.width > 0, rect.height > 0, let ctx = UIGraphicsGetCurrentContext() else { return }
        UIColor(red: 0x2B / 255.0, green: 0x2E / 255.0, blue: 0x33 / 255.0, alpha: 1).setFill()
        ctx.fill(rect)
        UIColor(red: 0x50 / 255.0, green: 0x54 / 255.0, blue: 0x5A / 255.0, alpha: 1).setStroke()
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        let text = "⌨ 软键盘 keyboard" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15),
            .foregroundColor: UIColor(red: 0xC8 / 255.0, green: 0xCC / 255.0, blue: 0xD2 / 255.0, alpha: 1),
        ]
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
    }
}
#endif
