import AppKit

/// 圓環圖示。沒有讀數時只有底圈。
public enum QuotaRing {
    public static func icon(_ percent: Int?) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY), radius = 6.25
            func stroke(_ degrees: Double, _ alpha: Double) {
                let path = NSBezierPath()
                path.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - degrees, clockwise: true)
                (path.lineWidth, path.lineCapStyle) = (2.5, degrees < 360 ? .round : .butt)
                NSColor.black.withAlphaComponent(alpha).setStroke()
                path.stroke()
            }
            stroke(360, 0.3)
            if let percent, percent > 0 { stroke(Double(min(percent, 100)) * 3.6, 1) }
            return true
        }
        image.isTemplate = true
        return image
    }
}
