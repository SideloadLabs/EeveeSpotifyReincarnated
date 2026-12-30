import Orion
import UIKit

class LyricsCellRTLHook: ClassHook<UITableViewCell> {
    typealias Group = BaseLyricsGroup

    func layoutSubviews() {
        orig.layoutSubviews()

        let className = NSStringFromClass(type(of: target))
        guard className.contains("Lyrics") && className.contains("Cell") else { return }

        applyRTLIfNeeded(in: target)
    }

    private func applyRTLIfNeeded(in view: UIView) {
        var queue = [view]
        while !queue.isEmpty {
            let current = queue.removeFirst()

            if let label = current as? UILabel, let text = label.text, !text.isEmpty {
                if text.isRTL {
                    if label.textAlignment != .right {
                        label.textAlignment = .right
                    }
                    if let attr = label.attributedText, attr.length > 0 {
                        let existingStyle = attr.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                        if existingStyle?.alignment != .right {
                            let mutable = NSMutableAttributedString(attributedString: attr)
                            let paragraphStyle = (existingStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                            paragraphStyle.alignment = .right
                            mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: attr.length))
                            label.attributedText = mutable
                        }
                    }
                }
            } else if let textView = current as? UITextView, let text = textView.text, !text.isEmpty {
                if text.isRTL && textView.textAlignment != .right {
                    textView.textAlignment = .right
                }
            }

            queue.append(contentsOf: current.subviews)
        }
    }
}
