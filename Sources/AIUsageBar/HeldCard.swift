import SwiftUI

/// 蓋在版面上的透明 view，拖曳時在這裡顯示手上的卡片。
/// 卡片是拿起當時的圖片，移動時只改圖層的位置，所以內容再複雜（圖表、熱力圖）也不會重畫，SwiftUI 也不必更新整頁。
final class HeldCardView: NSView {
    private var card: CALayer?
    override var isFlipped: Bool { true }

    func lift(_ frame: CGRect, inset: Double, scale: Double) -> Bool {
        // 從捲動的內容拍，捲到畫面外的部分才不會被切掉。
        guard let page = enclosingScrollView?.documentView else { return false }
        let content = frame.insetBy(dx: inset, dy: inset), area = convert(content, to: page)
        guard let photo = page.bitmapImageRepForCachingDisplay(in: area) else { return false }
        page.cacheDisplay(in: area, to: photo)

        let card = CALayer(), fill = CALayer(), picture = CALayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.backgroundColor = NSColor.windowBackgroundColor.cgColor
            fill.backgroundColor = NSColor.quinaryLabelColor.cgColor
            fill.borderColor = NSColor.quaternaryLabelColor.cgColor
        }
        (card.cornerRadius, fill.cornerRadius, fill.borderWidth) = (10, 10, 1)
        (card.bounds, card.position) = (CGRect(origin: .zero, size: frame.size), CGPoint(x: frame.midX, y: frame.midY))
        fill.frame = card.bounds
        fill.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        fill.masksToBounds = true
        picture.frame = CGRect(x: inset, y: inset, width: content.width, height: content.height)
        picture.contents = photo.cgImage
        // 有 shadowPath 就不必每一幀從內容算輪廓。
        card.shadowPath = CGPath(roundedRect: card.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        (card.shadowRadius, card.shadowOffset) = (14, CGSize(width: 0, height: 8))
        fill.addSublayer(picture)
        card.addSublayer(fill)
        wantsLayer = true
        layer?.addSublayer(card)
        self.card = card
        set(card, scale: scale, shadow: 0.3, spring: CASpringAnimation(perceptualDuration: 0.25, bounce: 0))
        return true
    }

    func move(to center: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card?.position = center
        CATransaction.commit()
    }

    /// 滑回空位，結束後移除。
    func land(in frame: CGRect?, isAnimated: Bool, completion: @escaping @MainActor () -> Void) {
        guard let card else { return completion() }
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                completion()
                // 等真正的卡片畫出來才拿掉圖片，不會閃一下。
                DispatchQueue.main.async { card.removeFromSuperlayer() }
            }
        }
        set(card, frame: frame, scale: 1, shadow: 0, spring: isAnimated ? CASpringAnimation(perceptualDuration: 0.35, bounce: 0.12) : nil)
        CATransaction.commit()
        self.card = nil
    }

    private func set(_ card: CALayer, frame: CGRect? = nil, scale: Double, shadow: Float, spring: CASpringAnimation?) {
        var changes: [(String, Any)] = [("transform.scale", scale), ("shadowOpacity", shadow)]
        if let frame { changes += [("position", CGPoint(x: frame.midX, y: frame.midY)), ("bounds.size", frame.size)] }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, value) in changes {
            if let animation = spring?.copy() as? CASpringAnimation {
                (animation.keyPath, animation.fromValue, animation.toValue) = (key, (card.presentation() ?? card).value(forKeyPath: key), value)
                card.add(animation, forKey: key)
            }
            card.setValue(value, forKeyPath: key)
        }
        CATransaction.commit()
    }

    func scroll(by distance: Double) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance))
        scroll.reflectScrolledClipView(clip)
    }
}
struct HeldCardLayer: NSViewRepresentable {
    let view: HeldCardView
    func makeNSView(context: Context) -> HeldCardView { view }
    func updateNSView(_ view: HeldCardView, context: Context) {}
}
