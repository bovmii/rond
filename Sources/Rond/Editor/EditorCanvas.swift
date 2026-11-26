import AppKit
import SwiftUI

/// Zone de travail : affiche la page et gère la souris pour chaque mode.
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    weak var model: EditorModel?

    private enum CropDrag {
        case none
        case new(CGPoint)
        case move(CGRect, CGPoint)
        case handle(Int, CGRect)
    }

    private var draft: Shape?
    private var draftRedaction: CGRect?
    private var dragStart: CGPoint = .zero
    private var cropDrag: CropDrag = .none
    private var cropCheckpointed = false
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private var textSize: CGFloat = 24
    private var lastMode: EditorMode?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Géométrie

    private var pageSize: CGSize { model?.pageSize ?? .zero }

    private var scale: CGFloat {
        guard pageSize.width > 0, pageSize.height > 0 else { return 1 }
        let available = bounds.insetBy(dx: 28, dy: 28)
        return max(0.01, min(available.width / pageSize.width, available.height / pageSize.height))
    }

    private var imageRect: CGRect {
        let size = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        return CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    private func toPage(_ point: NSPoint) -> CGPoint {
        CGPoint(x: (point.x - imageRect.minX) / scale, y: (point.y - imageRect.minY) / scale)
    }

    private func toView(_ rect: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + rect.minX * scale, y: imageRect.minY + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), pageSize.width), y: min(max(point.y, 0), pageSize.height))
    }

    func modelDidChange() {
        if lastMode != model?.mode {
            commitText()
            lastMode = model?.mode
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        guard let model else { return }
        switch model.mode {
        case .annotate: addCursorRect(imageRect, cursor: model.tool == .text ? .iBeam : .crosshair)
        case .redact: addCursorRect(imageRect, cursor: .crosshair)
        default: break
        }
    }

    // MARK: Dessin

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let model, let context = NSGraphicsContext.current?.cgContext, pageSize.width > 0 else { return }
        let rect = imageRect

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 12, color: CGColor(gray: 0, alpha: 0.3))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.restoreGState()

        let image = model.comparing ? model.basePreview : model.preview
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = .high
        if let image { context.draw(image, in: CGRect(origin: .zero, size: pageSize)) }
        if !model.comparing {
            let sourceScale = image.map { CGFloat($0.width) / pageSize.width } ?? 1
            for redaction in model.state.redactions[model.page] ?? [] {
                ShapeRenderer.drawRedaction(redaction, source: image, sourceScale: sourceScale, in: context)
            }
            if let draftRedaction {
                ShapeRenderer.drawRedaction(Redaction(rect: draftRedaction, style: model.redactStyle),
                                            source: image, sourceScale: sourceScale, in: context)
            }
            for shape in model.state.shapes[model.page] ?? [] { ShapeRenderer.draw(shape, in: context) }
            if let draft { ShapeRenderer.draw(draft, in: context) }
        }
        context.restoreGState()

        drawCropOverlay(model)
    }

    private func drawCropOverlay(_ model: EditorModel) {
        let active = model.mode == .crop
        guard let crop = model.cropRect ?? (active ? model.fullRect : nil) else { return }
        let frame = toView(crop)
        let dim = NSBezierPath(rect: imageRect)
        dim.append(NSBezierPath(rect: frame))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(active ? 0.5 : 0.3).setFill()
        dim.fill()
        guard active else { return }

        NSColor.white.withAlphaComponent(0.55).setStroke()
        let thirds = NSBezierPath()
        thirds.lineWidth = 0.5
        for fraction in [1.0 / 3, 2.0 / 3] {
            thirds.move(to: NSPoint(x: frame.minX + frame.width * fraction, y: frame.minY))
            thirds.line(to: NSPoint(x: frame.minX + frame.width * fraction, y: frame.maxY))
            thirds.move(to: NSPoint(x: frame.minX, y: frame.minY + frame.height * fraction))
            thirds.line(to: NSPoint(x: frame.maxX, y: frame.minY + frame.height * fraction))
        }
        thirds.stroke()

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: frame.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()

        NSColor.white.setFill()
        for (index, point) in handlePoints(frame).enumerated() {
            let size: CGFloat = index < 4 ? 10 : 8
            NSBezierPath(roundedRect: NSRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size),
                         xRadius: 2, yRadius: 2).fill()
        }
    }

    /// 0–3 : coins (bas-gauche, bas-droite, haut-droite, haut-gauche) · 4–7 : milieux (bas, droite, haut, gauche).
    private func handlePoints(_ frame: CGRect) -> [CGPoint] {
        [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
         CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY),
         CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.midY),
         CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.midY)]
    }

    // MARK: Souris

    override func mouseDown(with event: NSEvent) {
        guard let model, pageSize.width > 0 else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        if textField != nil { commitText(); return }
        window?.makeFirstResponder(self)
        let point = clamp(toPage(viewPoint))

        switch model.mode {
        case .crop:
            beginCrop(viewPoint: viewPoint, point: point)
        case .annotate:
            if model.tool == .text {
                if imageRect.contains(viewPoint) { startText(at: viewPoint) }
                return
            }
            let width = model.weight.rawValue / scale
            draft = Shape(kind: model.tool, points: model.tool.isFreehand ? [point] : [point, point],
                          color: model.color, width: width)
        case .redact:
            dragStart = point
            draftRedaction = CGRect(origin: point, size: .zero)
        case .adjust:
            model.comparing = true
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model else { return }
        let point = clamp(toPage(convert(event.locationInWindow, from: nil)))
        switch model.mode {
        case .crop:
            updateCrop(point)
        case .annotate:
            guard var shape = draft else { return }
            if shape.kind.isFreehand {
                if let last = shape.points.last, hypot(point.x - last.x, point.y - last.y) * scale > 1.5 {
                    shape.points.append(point)
                }
            } else {
                shape.points[1] = point
            }
            draft = shape
        case .redact:
            draftRedaction = ShapeRenderer.rect(dragStart, point)
        case .adjust:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { return }
        switch model.mode {
        case .crop:
            endCrop()
        case .annotate:
            if let shape = draft {
                let isDot = shape.points.count >= 2 && !shape.kind.isFreehand
                    && hypot(shape.points[1].x - shape.points[0].x, shape.points[1].y - shape.points[0].y) * scale < 3
                if !isDot { model.addShape(shape) }
            }
            draft = nil
        case .redact:
            if let rect = draftRedaction, rect.width * scale > 3, rect.height * scale > 3 { model.addRedaction(rect) }
            draftRedaction = nil
        case .adjust:
            model.comparing = false
        }
        needsDisplay = true
    }

    // MARK: Recadrage

    private func beginCrop(viewPoint: NSPoint, point: CGPoint) {
        guard let model else { return }
        cropCheckpointed = false
        let current = model.cropRect ?? model.fullRect
        let handles = handlePoints(toView(current))
        let locked = model.cropRatio.value(for: pageSize) != nil
        if let index = handles.firstIndex(where: { hypot($0.x - viewPoint.x, $0.y - viewPoint.y) < 11 }),
           index < 4 || !locked {
            cropDrag = .handle(index, current)
        } else if model.cropRect != nil, current.contains(point) {
            cropDrag = .move(current, point)
        } else {
            cropDrag = .new(point)
        }
    }

    private func updateCrop(_ point: CGPoint) {
        guard let model else { return }
        let full = model.fullRect
        let ratio = model.cropRatio.value(for: pageSize)
        var rect: CGRect

        switch cropDrag {
        case .none:
            return
        case .new(let start):
            rect = ratio.map { constrained(anchor: start, toward: point, ratio: $0, within: full) }
                ?? ShapeRenderer.rect(start, point)
        case .move(let start, let origin):
            rect = start.offsetBy(dx: point.x - origin.x, dy: point.y - origin.y)
            rect.origin.x = min(max(rect.minX, 0), full.width - rect.width)
            rect.origin.y = min(max(rect.minY, 0), full.height - rect.height)
        case .handle(let index, let start):
            if index < 4 {
                let opposite = handlePoints(start)[(index + 2) % 4]
                rect = ratio.map { constrained(anchor: opposite, toward: point, ratio: $0, within: full) }
                    ?? ShapeRenderer.rect(opposite, point)
            } else {
                var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
                switch index {
                case 4: minY = min(point.y, maxY - 1)
                case 5: maxX = max(point.x, minX + 1)
                case 6: maxY = max(point.y, minY + 1)
                default: minX = min(point.x, maxX - 1)
                }
                rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
        }

        rect = rect.intersection(full)
        guard rect.width * scale >= 1, rect.height * scale >= 1 else { return }
        if !cropCheckpointed { model.checkpoint(); cropCheckpointed = true }
        model.setCropLive(rect)
    }

    private func constrained(anchor: CGPoint, toward point: CGPoint, ratio: CGFloat, within full: CGRect) -> CGRect {
        var width = abs(point.x - anchor.x), height = abs(point.y - anchor.y)
        if width / max(height, 0.001) > ratio { width = height * ratio } else { height = width / ratio }
        let maxWidth = point.x >= anchor.x ? full.maxX - anchor.x : anchor.x - full.minX
        let maxHeight = point.y >= anchor.y ? full.maxY - anchor.y : anchor.y - full.minY
        if width > maxWidth { width = maxWidth; height = width / ratio }
        if height > maxHeight { height = maxHeight; width = height * ratio }
        return CGRect(x: point.x >= anchor.x ? anchor.x : anchor.x - width,
                      y: point.y >= anchor.y ? anchor.y : anchor.y - height,
                      width: width, height: height)
    }

    private func endCrop() {
        defer { cropDrag = .none }
        guard let model, let crop = model.cropRect else { return }
        let tooSmall = crop.width * scale < 12 || crop.height * scale < 12
        let isFull = abs(crop.width - pageSize.width) < 0.5 && abs(crop.height - pageSize.height) < 0.5
        if tooSmall || isFull { model.setCropLive(nil) }
    }

    // MARK: Texte

    private func startText(at viewPoint: NSPoint) {
        guard let model else { return }
        let size = model.weight.fontSize
        let field = NSTextField(frame: NSRect(x: viewPoint.x - 2, y: viewPoint.y - size * 1.35,
                                              width: max(160, bounds.maxX - viewPoint.x - 12), height: size * 1.4))
        field.font = .systemFont(ofSize: size, weight: .semibold)
        field.textColor = model.color.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Texte"
        field.delegate = self
        field.target = self
        field.action = #selector(textCommitted)
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
        textOrigin = toPage(viewPoint)
        textSize = size
    }

    @objc private func textCommitted() { commitText() }

    func controlTextDidEndEditing(_ notification: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            textField?.stringValue = ""
            commitText()
            return true
        }
        return false
    }

    private func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard let model, !text.isEmpty else { return }
        model.addShape(Shape(kind: .text, points: [textOrigin], color: model.color, width: 0,
                             text: text, fontSize: textSize / scale))
    }
}

struct EditorCanvas: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeNSView(context: Context) -> EditorCanvasView {
        let view = EditorCanvasView()
        view.model = model
        return view
    }

    func updateNSView(_ view: EditorCanvasView, context: Context) {
        view.model = model
        view.modelDidChange()
    }
}
