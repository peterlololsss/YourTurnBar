import AgentUI
import AppKit

/// A listening agent with a signal for proactive updates and requests.
@MainActor
enum StatusGlyph {
    private enum Shape: Equatable { case quiet, unread, attention, unavailable }
    private static let quiet = make(.quiet)
    private static let unread = make(.unread)
    private static let attention = make(.attention)
    private static let unavailable = make(.unavailable)

    static func image(for state: IconState) -> NSImage {
        switch state {
        case .quiet: quiet
        case .news: unread
        case .needsUser: attention
        case .cannotRead: unavailable
        }
    }

    private static func make(_ shape: Shape) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(1.3)

            func line(from start: CGPoint, to end: CGPoint) {
                context.move(to: start)
                context.addLine(to: end)
                context.strokePath()
            }

            func dot(_ x: CGFloat, _ y: CGFloat, diameter: CGFloat) {
                context.fillEllipse(in: CGRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter))
            }

            if shape == .unavailable { context.beginTransparencyLayer(auxiliaryInfo: nil) }

            // The two eyes stay visible at regular menu bar size.
            let face = CGRect(x: 1.85, y: 2.4, width: 9.2, height: 7.6)
            context.addPath(CGPath(roundedRect: face, cornerWidth: 2.6, cornerHeight: 2.6, transform: nil))
            context.strokePath()
            dot(4.75, 6.15, diameter: 1.5)
            dot(8.15, 6.15, diameter: 1.5)

            if shape == .attention {
                line(from: CGPoint(x: 14.2, y: 13.7), to: CGPoint(x: 14.2, y: 9.2))
                dot(14.2, 6.4, diameter: 1.65)
            } else {
                func pulse(radius: CGFloat) {
                    context.addArc(
                        center: CGPoint(x: 9.15, y: 7.85), radius: radius, startAngle: .pi * 0.08, endAngle: .pi * 0.44, clockwise: false)
                    context.strokePath()
                }
                pulse(radius: 4.05)
                if shape == .unread {
                    dot(14.55, 12.75, diameter: 3.3)
                } else {
                    pulse(radius: 6.45)
                }
            }

            if shape == .unavailable {
                // Knock out a gap around the slash on either menu bar appearance.
                let start = CGPoint(x: 3.1, y: 13.35)
                let end = CGPoint(x: 15.3, y: 2.0)
                context.setBlendMode(.copy)
                context.setStrokeColor(NSColor.clear.cgColor)
                context.setLineWidth(3.75)
                line(from: start, to: end)
                context.setBlendMode(.normal)
                context.setStrokeColor(NSColor.black.cgColor)
                context.setLineWidth(1.4)
                line(from: start, to: end)
                context.endTransparencyLayer()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
