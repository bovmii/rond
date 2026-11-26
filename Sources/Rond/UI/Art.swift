import AppKit

/// Icône de l'app et de la barre des menus, dessinées en code.
@MainActor
enum Art {
    static func statusIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            NSColor.black.setFill()
            NSColor.black.setStroke()
            for index in 0..<6 {
                let path = RingGeometry.segmentPath(center: center, index: index, count: 6,
                                                    inner: 3.6, outer: 8.4, gap: 1.5, corner: 0.7)
                path.fill()
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func appIcon(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawAppIcon(in: rect)
            return true
        }
    }

    static func drawAppIcon(in rect: NSRect) {
        let s = rect.width / 1024
        let body = NSRect(x: rect.minX + 100 * s, y: rect.minY + 100 * s, width: 824 * s, height: 824 * s)
        let squircle = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 22 * s
        shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        shadow.set()
        NSColor(srgbRed: 1, green: 0.45, blue: 0.25, alpha: 1).setFill()
        squircle.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGradient(colors: [
            NSColor(srgbRed: 1.0, green: 0.74, blue: 0.33, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.42, blue: 0.24, alpha: 1),
            NSColor(srgbRed: 0.91, green: 0.27, blue: 0.48, alpha: 1),
        ])?.draw(in: squircle, angle: -60)

        let center = NSPoint(x: body.midX, y: body.midY)
        for index in 0..<6 {
            let path = RingGeometry.segmentPath(center: center, index: index, count: 6,
                                                inner: 150 * s, outer: 318 * s, gap: 24 * s, corner: 24 * s)
            RingGeometry.paint(path, color: index == 1 ? NSColor.white : NSColor(srgbRed: 1, green: 0.95, blue: 0.9, alpha: 0.62))
        }
        NSColor(srgbRed: 1, green: 0.98, blue: 0.95, alpha: 0.95).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 108 * s, y: center.y - 108 * s, width: 216 * s, height: 216 * s)).fill()
    }
}
