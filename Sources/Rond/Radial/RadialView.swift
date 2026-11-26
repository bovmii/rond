import AppKit

enum RingGeometry {
    /// Part d'anneau aux coins arrondis. La part 0 est centrée en haut, puis sens horaire.
    static func segmentPath(center c: NSPoint, index: Int, count: Int,
                            inner: CGFloat, outer: CGFloat, gap: CGFloat, corner: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = corner * 2
        path.lineJoinStyle = .round
        let ro = outer - corner, ri = inner + corner
        if count <= 1 {
            path.appendOval(in: NSRect(x: c.x - ro, y: c.y - ro, width: ro * 2, height: ro * 2))
            path.appendOval(in: NSRect(x: c.x - ri, y: c.y - ri, width: ri * 2, height: ri * 2))
            path.windingRule = .evenOdd
            return path
        }
        let span = 360 / CGFloat(count)
        let mid = 90 - CGFloat(index) * span
        let start = mid + span / 2, end = mid - span / 2
        let g = gap + corner * 2
        func delta(_ r: CGFloat) -> CGFloat { asin(min(1, (g / 2) / r)) * 180 / .pi }
        path.appendArc(withCenter: c, radius: ro, startAngle: start - delta(ro), endAngle: end + delta(ro), clockwise: true)
        path.appendArc(withCenter: c, radius: ri, startAngle: end + delta(ri), endAngle: start - delta(ri), clockwise: false)
        path.close()
        return path
    }

    /// Remplit la part (forme + contour arrondi) sans double opacité sur les bords.
    static func paint(_ path: NSBezierPath, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let opaque = color.withAlphaComponent(1)
        context.saveGState()
        context.setAlpha(color.alphaComponent)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        opaque.setFill()
        opaque.setStroke()
        path.fill()
        path.stroke()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    static func midAngle(index: Int, count: Int) -> CGFloat {
        (90 - CGFloat(index) * 360 / CGFloat(max(count, 1))) * .pi / 180
    }
}

enum Palette {
    static let accent = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.16, alpha: 1)

    static func segment(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.25, green: 0.21, blue: 0.19, alpha: 0.92)
             : NSColor(srgbRed: 1.0, green: 0.94, blue: 0.88, alpha: 0.93)
    }
    static func text(_ dark: Bool) -> NSColor {
        dark ? NSColor(white: 0.95, alpha: 1) : NSColor(srgbRed: 0.27, green: 0.17, blue: 0.12, alpha: 1)
    }
    /// Anneau des outils : un ton plus clair pour le distinguer des formats.
    static func outerSegment(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.20, green: 0.17, blue: 0.16, alpha: 0.9)
             : NSColor(srgbRed: 1.0, green: 0.975, blue: 0.95, alpha: 0.9)
    }
    static func secondaryText(_ dark: Bool) -> NSColor { text(dark).withAlphaComponent(0.55) }
    static func hub(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.17, green: 0.15, blue: 0.14, alpha: 0.96)
             : NSColor(srgbRed: 1.0, green: 0.975, blue: 0.95, alpha: 0.97)
    }
    static func hubHover(_ dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.33, green: 0.27, blue: 0.25, alpha: 0.97)
             : NSColor(srgbRed: 0.96, green: 0.88, blue: 0.84, alpha: 0.97)
    }
}

/// Le cercle : anneau intérieur (formats), anneau extérieur (outils et actions), centre pour annuler.
final class RadialView: NSView {
    static let hubRadius: CGFloat = 56
    static let singleRingOuter: CGFloat = 148
    static let innerRingOuter: CGFloat = 142
    static let outerRingInner: CGFloat = 148
    static let outerRingOuter: CGFloat = 238
    static let gap: CGFloat = 5
    static let corner: CGFloat = 10
    static let margin: CGFloat = 14

    static func outerRadius(for model: RingModel) -> CGFloat {
        model.outer.isEmpty ? singleRingOuter : outerRingOuter
    }

    static func size(for model: RingModel) -> NSSize {
        let side = (outerRadius(for: model) + margin) * 2
        return NSSize(width: side, height: side)
    }

    enum Zone: Equatable { case none, hub, inner(Int), outer(Int) }

    var model = RingModel.empty { didSet { zone = .none; needsDisplay = true } }
    var onDrop: ((RingItem, [URL]) -> Void)?

    private(set) var zone: Zone = .none { didSet { if zone != oldValue { needsDisplay = true } } }
    private var progress: CGFloat = 1
    private var animationStart: CFTimeInterval = 0
    private var animationTimer: Timer?

    private var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }
    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    private var hasOuter: Bool { !model.outer.isEmpty }
    private var innerBand: (CGFloat, CGFloat) { (Self.hubRadius, hasOuter ? Self.innerRingOuter : Self.singleRingOuter) }
    private var outerBand: (CGFloat, CGFloat) { (Self.outerRingInner, Self.outerRingOuter) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) indisponible") }

    func setZoneForSnapshot(_ zone: Zone) { self.zone = zone }

    func item(for zone: Zone) -> RingItem? {
        switch zone {
        case .inner(let index) where index < model.inner.count: return model.inner[index]
        case .outer(let index) where index < model.outer.count: return model.outer[index]
        default: return nil
        }
    }

    func zone(at point: NSPoint) -> Zone {
        let dx = point.x - center.x, dy = point.y - center.y
        let distance = hypot(dx, dy)
        if distance < Self.hubRadius - 2 { return .hub }
        var clockwiseFromTop = 90 - atan2(dy, dx) * 180 / .pi
        clockwiseFromTop = clockwiseFromTop.truncatingRemainder(dividingBy: 360)
        if clockwiseFromTop < 0 { clockwiseFromTop += 360 }
        func index(_ count: Int) -> Int {
            let span = 360 / CGFloat(count)
            return Int((clockwiseFromTop + span / 2) / span) % count
        }
        let boundary = hasOuter ? (Self.innerRingOuter + Self.outerRingInner) / 2 : .infinity
        if distance < boundary {
            return model.inner.isEmpty ? .none : .inner(index(model.inner.count))
        }
        return .outer(index(model.outer.count))
    }

    // MARK: Animation d'apparition

    func animateIn() {
        animationTimer?.invalidate()
        progress = 0
        animationStart = CACurrentMediaTime()
        needsDisplay = true
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = min(1, (CACurrentMediaTime() - self.animationStart) / 0.2)
                self.progress = CGFloat(t)
                self.needsDisplay = true
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private static func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.4, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }

    // MARK: Glisser-déposer

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { zone = .none }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { item(for: zone) != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let item = item(for: zone) else { return false }
        let dropped = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let urls = dropped.isEmpty ? model.urls : dropped
        DispatchQueue.main.async { [weak self] in self?.onDrop?(item, urls) }
        return true
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        zone = zone(at: convert(sender.draggingLocation, from: nil))
        guard item(for: zone) != nil else { return [] }
        // On choisit une opération permise par la source, jamais « déplacer » : l'original n'est pas touché.
        let allowed = sender.draggingSourceOperationMask
        for operation: NSDragOperation in [.copy, .generic, .link] where allowed.contains(operation) {
            return operation
        }
        return []
    }

    // MARK: Dessin

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDark
        let c = center
        let scale = 0.86 + 0.14 * Self.easeOutBack(progress)
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: c.x, yBy: c.y)
        transform.scale(by: scale)
        transform.translateX(by: -c.x, yBy: -c.y)
        transform.concat()

        drawRing(model.inner, band: innerBand, outer: false, dark: dark)
        drawRing(model.outer, band: outerBand, outer: true, dark: dark)

        let hubRadius = Self.hubRadius - 7
        let hub = NSBezierPath(ovalIn: NSRect(x: c.x - hubRadius, y: c.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2))
        (zone == .hub ? Palette.hubHover(dark) : Palette.hub(dark)).setFill()
        hub.fill()
        drawHub(dark: dark, radius: hubRadius)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRing(_ items: [RingItem], band: (CGFloat, CGFloat), outer: Bool, dark: Bool) {
        let count = items.count
        for (index, item) in items.enumerated() {
            let hovered = zone == (outer ? .outer(index) : .inner(index))
            let path = RingGeometry.segmentPath(center: center, index: index, count: count, inner: band.0,
                                                outer: band.1, gap: Self.gap, corner: Self.corner)
            let fill = hovered ? Palette.accent : (outer ? Palette.outerSegment(dark) : Palette.segment(dark))
            RingGeometry.paint(path, color: fill)
            drawLabel(item, index: index, count: count, band: band, hovered: hovered, dark: dark)
        }
    }

    private func drawLabel(_ item: RingItem, index: Int, count: Int, band: (CGFloat, CGFloat), hovered: Bool, dark: Bool) {
        let angle = RingGeometry.midAngle(index: index, count: count)
        let radius = (band.0 + band.1) / 2 + 3
        let point = NSPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        let span = 2 * CGFloat.pi / CGFloat(max(count, 1))
        let maxWidth = min(92, 2 * radius * sin(min(span, .pi) / 2) - 14)
        let color = hovered ? NSColor.white : Palette.text(dark)

        if let symbol = item.symbol,
           let image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))) {
            let size = image.size
            image.draw(in: NSRect(x: point.x - size.width / 2, y: point.y + 1, width: size.width, height: size.height))
            drawText(item.title.uppercased(), at: NSPoint(x: point.x, y: point.y - 9),
                     font: Self.rounded(9.5, .bold), color: color, kern: 0.5, maxWidth: maxWidth)
        } else {
            drawText(item.title, at: point, font: Self.rounded(14, .bold), color: color, kern: 0.6, maxWidth: maxWidth)
        }
    }

    private func drawHub(dark: Bool, radius: CGFloat) {
        let primary = Palette.text(dark), secondary = Palette.secondaryText(dark)
        let width = radius * 2 - 14
        var line1 = model.sourceLabel
        var line2: String?
        if zone == .hub {
            line1 = "Annuler"
            line2 = "relâcher ici"
        } else if let item = item(for: zone) {
            if case .convert = item.action {
                line1 = model.urls.count > 1 ? "→ \(item.title)" : "\(model.sourceLabel) → \(item.title)"
                line2 = model.urls.count > 1 ? model.sourceLabel : "convertir"
            } else {
                line1 = item.title
                line2 = item.subtitle
            }
        }
        if let line2 {
            drawText(line1, at: NSPoint(x: center.x, y: center.y + 6), font: Self.rounded(13.5, .bold),
                     color: primary, kern: 0.2, maxWidth: width)
            drawText(line2, at: NSPoint(x: center.x, y: center.y - 10), font: Self.rounded(9.5, .semibold),
                     color: secondary, kern: 0.2, maxWidth: width)
        } else {
            drawText(line1, at: center, font: Self.rounded(14, .bold), color: primary, kern: 0.3, maxWidth: width)
        }
    }

    private func drawText(_ string: String, at point: NSPoint, font: NSFont, color: NSColor, kern: CGFloat, maxWidth: CGFloat) {
        var currentFont = font
        var attributes: [NSAttributedString.Key: Any] = [.font: currentFont, .foregroundColor: color, .kern: kern]
        var size = (string as NSString).size(withAttributes: attributes)
        while size.width > maxWidth && currentFont.pointSize > 7 {
            currentFont = NSFont(descriptor: currentFont.fontDescriptor, size: currentFont.pointSize - 0.5) ?? currentFont
            attributes[.font] = currentFont
            size = (string as NSString).size(withAttributes: attributes)
        }
        (string as NSString).draw(at: NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), withAttributes: attributes)
    }

    static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
