import Foundation
import QuartzCore

/// Returns the visible string owned by a CATextLayer.
///
/// CATextLayer is not a UIView, so its contents never reach the UIKit text or
/// accessibility extraction paths used by the snapshot collector.
func catTextLayerText(_ layer: CALayer) -> String? {
    guard let textLayer = layer as? CATextLayer else { return nil }

    switch textLayer.string {
    case let attributed as NSAttributedString:
        return attributed.string
    case let string as NSString:
        return string as String
    case let string as String:
        return string
    default:
        return nil
    }
}

#if canImport(UIKit)
import CoreText
import UIKit

/// CATextLayer 的文字样式（字体、颜色、对齐）。它不是 UIView，走不到 UILabel 那条取样式的路，此前快照里
/// 只有字、没有字号与颜色（优酷剧集按钮上的「VIP」角标就是 iconfont 画在 CATextLayer 里）。
///
/// 按 CATextLayer 自己的规则：`string` 是富文本时只看第一段的属性，缺的按 CoreText 的缺省（Helvetica 12、黑色），
/// 图层的 font / fontSize / foregroundColor 不起作用；纯文本时用图层的这三项，缺省是 Helvetica、36、白色。
func catTextLayerStyle(_ layer: CALayer?) -> CustomTextStyle? {
    guard let textLayer = layer as? CATextLayer, textLayer.string != nil else { return nil }
    let font: UIFont?
    let color: UIColor?
    let paragraph: NSParagraphStyle?
    if let attributed = textLayer.string as? NSAttributedString {
        let first = attributed.length > 0 ? attributed.attributes(at: 0, effectiveRange: nil) : [:]
        font = catTextFont(first[.font], size: nil) ?? UIFont(name: "Helvetica", size: 12)
        color = catTextColor(first[.foregroundColor] ?? first[NSAttributedString.Key(kCTForegroundColorAttributeName as String)]) ?? .black
        paragraph = first[.paragraphStyle] as? NSParagraphStyle
    } else {
        font = catTextFont(textLayer.font ?? ("Helvetica" as NSString), size: textLayer.fontSize)
        color = textLayer.foregroundColor.map { UIColor(cgColor: $0) } ?? .white
        paragraph = nil
    }
    let lineHeight: Double?
    if let minimum = paragraph?.minimumLineHeight, minimum > 0 {
        lineHeight = round2(Double(minimum))
    } else {
        lineHeight = font.map { round2(Double($0.lineHeight)) }
    }
    return CustomTextStyle(
        font: font,
        color: color,
        lineHeight: lineHeight,
        lineSpacing: paragraph.flatMap { $0.lineSpacing > 0 ? round2(Double($0.lineSpacing)) : nil },
        maxLines: textLayer.isWrapped ? 0 : 1,
        alignment: catTextAlignment(textLayer.alignmentMode),
        lineCount: nil,
        truncated: nil,
        innerBounds: nil
    )
}

/// CATextLayer 认的字体写法：UIFont / CTFont（两者免费桥接）、CGFont、字体名。[size] 为 nil 时用字体自己的字号。
private func catTextFont(_ value: Any?, size: CGFloat?) -> UIFont? {
    guard let value else { return nil }
    let ref = value as CFTypeRef
    if CFGetTypeID(ref) == CTFontGetTypeID() {
        let ctFont = ref as! CTFont
        let pointSize = size ?? CTFontGetSize(ctFont)
        return unsafeBitCast(CTFontCreateCopyWithAttributes(ctFont, pointSize, nil, nil), to: UIFont.self)
    }
    if CFGetTypeID(ref) == CGFont.typeID {
        guard let pointSize = size, pointSize > 0 else { return nil }
        return unsafeBitCast(CTFontCreateWithGraphicsFont(ref as! CGFont, pointSize, nil, nil), to: UIFont.self)
    }
    if let name = value as? String, let pointSize = size, pointSize > 0 {
        return UIFont(name: name, size: pointSize) ?? unsafeBitCast(CTFontCreateWithName(name as CFString, pointSize, nil), to: UIFont.self)
    }
    return nil
}

private func catTextColor(_ value: Any?) -> UIColor? {
    guard let value else { return nil }
    if let color = value as? UIColor { return color }
    let ref = value as CFTypeRef
    return CFGetTypeID(ref) == CGColor.typeID ? UIColor(cgColor: ref as! CGColor) : nil
}

private func catTextAlignment(_ mode: CATextLayerAlignmentMode) -> NSTextAlignment {
    switch mode {
    case .left: return .left
    case .right: return .right
    case .center: return .center
    case .justified: return .justified
    default: return .natural
    }
}
#endif
