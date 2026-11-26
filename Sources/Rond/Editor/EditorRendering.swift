import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import PDFKit
import SwiftUI
import Vision

// MARK: - Types de l'éditeur

enum EditorMode: String, CaseIterable, Identifiable {
    case crop, annotate, redact, adjust
    var id: String { rawValue }

    var title: String {
        switch self {
        case .crop: return "Rogner"
        case .annotate: return "Annoter"
        case .redact: return "Caviarder"
        case .adjust: return "Retoucher"
        }
    }

    var symbol: String {
        switch self {
        case .crop: return "crop"
        case .annotate: return "scribble.variable"
        case .redact: return "eye.slash"
        case .adjust: return "slider.horizontal.3"
        }
    }
}

struct RGBA: Hashable, Sendable {
    var r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1

    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }

    static let palette: [RGBA] = [
        RGBA(0xFF3B30), RGBA(0xFF9500), RGBA(0xFFCC00), RGBA(0x34C759),
        RGBA(0x007AFF), RGBA(0xAF52DE), RGBA(0x1C1C1E), RGBA(0xFFFFFF),
    ]
}

enum ShapeKind: String, CaseIterable, Identifiable, Sendable {
    case pen, highlighter, arrow, rectangle, ellipse, text
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: return "Stylo"
        case .highlighter: return "Surligneur"
        case .arrow: return "Flèche"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Texte"
        }
    }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        }
    }

    var isFreehand: Bool { self == .pen || self == .highlighter }
}

enum StrokeWeight: CGFloat, CaseIterable, Identifiable {
    case thin = 2, medium = 4, thick = 8
    var id: CGFloat { rawValue }
    var title: String {
        switch self {
        case .thin: return "Fin"
        case .medium: return "Moyen"
        case .thick: return "Épais"
        }
    }
    var fontSize: CGFloat {
        switch self {
        case .thin: return 16
        case .medium: return 24
        case .thick: return 36
        }
    }
}

/// Toutes les coordonnées sont dans « l'espace page » : pixels de l'image (ou points de la page PDF), origine en bas à gauche.
struct Shape: Identifiable, Equatable, Sendable {
    var id = UUID()
    var kind: ShapeKind
    var points: [CGPoint]
    var color: RGBA
    var width: CGFloat
    var text = ""
    var fontSize: CGFloat = 0
}

enum RedactStyle: String, CaseIterable, Identifiable, Sendable {
    case black = "Noir", pixels = "Pixels"
    var id: String { rawValue }
}

struct Redaction: Identifiable, Equatable, Sendable {
    var id = UUID()
    var rect: CGRect
    var style: RedactStyle
}

struct Adjustments: Equatable, Sendable {
    var auto = false
    var exposure: Double = 0
    var contrast: Double = 1
    var saturation: Double = 1
    var warmth: Double = 0
    var sharpness: Double = 0
    var mono = false

    var isNeutral: Bool { self == Adjustments() }
}

struct EditState: Equatable, Sendable {
    var shapes: [Int: [Shape]] = [:]
    var redactions: [Int: [Redaction]] = [:]
    /// Cadre normalisé (0…1), commun à toutes les pages.
    var crop: CGRect?
    var adjust = Adjustments()

    var hasShapes: Bool { shapes.values.contains { !$0.isEmpty } }
    var hasRedactions: Bool { redactions.values.contains { !$0.isEmpty } }
    var hasChanges: Bool { crop != nil || hasShapes || hasRedactions || !adjust.isNeutral }

    var tag: String {
        var tags: [String] = []
        if crop != nil { tags.append("rogné") }
        if hasShapes { tags.append("annoté") }
        if hasRedactions { tags.append("caviardé") }
        if !adjust.isNeutral { tags.append("retouché") }
        return tags.count == 1 ? tags[0] : "modifié"
    }

    func cropRect(in size: CGSize) -> CGRect {
        guard let crop else { return CGRect(origin: .zero, size: size) }
        return CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                      width: crop.width * size.width, height: crop.height * size.height)
    }
}

enum CropRatio: String, CaseIterable, Identifiable {
    case free = "Libre", original = "Original", square = "1:1", fourThree = "4:3", threeTwo = "3:2"
    case sixteenNine = "16:9", nineSixteen = "9:16"
    var id: String { rawValue }

    func value(for size: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return size.height > 0 ? size.width / size.height : nil
        case .square: return 1
        case .fourThree: return 4 / 3
        case .threeTwo: return 3 / 2
        case .sixteenNine: return 16 / 9
        case .nineSixteen: return 9 / 16
        }
    }
}

// MARK: - Dessin des annotations et des zones masquées

enum ShapeRenderer {
    static func draw(_ shape: Shape, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(shape.color.cgColor)
        context.setFillColor(shape.color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(shape.width)

        switch shape.kind {
        case .pen:
            context.addPath(smoothPath(shape.points))
            context.strokePath()
        case .highlighter:
            context.setBlendMode(.multiply)
            context.setAlpha(0.4)
            context.setLineWidth(shape.width * 4)
            context.setLineCap(.square)
            context.addPath(smoothPath(shape.points))
            context.strokePath()
        case .rectangle:
            guard shape.points.count >= 2 else { return }
            context.stroke(rect(shape.points[0], shape.points[1]))
        case .ellipse:
            guard shape.points.count >= 2 else { return }
            context.strokeEllipse(in: rect(shape.points[0], shape.points[1]))
        case .arrow:
            guard shape.points.count >= 2 else { return }
            arrow(from: shape.points[0], to: shape.points[1], width: shape.width, in: context)
        case .text:
            drawText(shape, in: context)
        }
    }

    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            path.addLine(to: points.count == 2 ? points[1] : first)
            return path
        }
        for index in 1..<(points.count - 1) {
            let next = points[index + 1]
            let mid = CGPoint(x: (points[index].x + next.x) / 2, y: (points[index].y + next.y) / 2)
            path.addQuadCurve(to: mid, control: points[index])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    private static func arrow(from start: CGPoint, to end: CGPoint, width: CGFloat, in context: CGContext) {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let head = min(width * 4.5, length * 0.6)
        let ux = dx / length, uy = dy / length
        let base = CGPoint(x: end.x - ux * head, y: end.y - uy * head)
        context.move(to: start)
        context.addLine(to: base)
        context.strokePath()
        let spread = head * 0.6
        context.move(to: end)
        context.addLine(to: CGPoint(x: base.x - uy * spread, y: base.y + ux * spread))
        context.addLine(to: CGPoint(x: base.x + uy * spread, y: base.y - ux * spread))
        context.closePath()
        context.fillPath()
    }

    private static func drawText(_ shape: Shape, in context: CGContext) {
        guard let origin = shape.points.first, shape.fontSize > 0 else { return }
        let font = NSFont.systemFont(ofSize: shape.fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): shape.color.cgColor,
        ]
        context.textMatrix = .identity
        var y = origin.y
        for line in shape.text.components(separatedBy: "\n") {
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
            y -= ascent
            context.textPosition = CGPoint(x: origin.x, y: y)
            CTLineDraw(ctLine, context)
            y -= descent + leading
        }
    }

    /// `source` : l'image de la page ; `sourceScale` : pixels de `source` par unité de l'espace page.
    static func drawRedaction(_ redaction: Redaction, source: CGImage?, sourceScale: CGFloat, in context: CGContext) {
        let rect = redaction.rect
        if redaction.style == .pixels, let source,
           let pixelated = pixelate(rect, source: source, scale: sourceScale) {
            context.saveGState()
            context.interpolationQuality = .none
            context.draw(pixelated, in: rect)
            context.restoreGState()
            return
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(rect)
    }

    private static func pixelate(_ rect: CGRect, source: CGImage, scale: CGFloat) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        // cropping(to:) compte les lignes depuis le haut de l'image.
        let pixelRect = CGRect(x: rect.minX * scale, y: CGFloat(source.height) - rect.maxY * scale,
                               width: rect.width * scale, height: rect.height * scale).integral.intersection(bounds)
        guard !pixelRect.isEmpty, let region = source.cropping(to: pixelRect) else { return nil }
        let longest = max(rect.width, rect.height)
        let columns = max(1, Int((rect.width / longest * 12).rounded()))
        let rows = max(1, Int((rect.height / longest * 12).rounded()))
        guard let tiny = ImageKit.context(width: columns, height: rows, like: source) else { return nil }
        tiny.interpolationQuality = .medium
        tiny.draw(region, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        return tiny.makeImage()
    }
}

// MARK: - Retouche (Core Image)

enum Adjuster {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ adjustments: Adjustments, to image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        var output = input
        if adjustments.auto {
            for filter in output.autoAdjustmentFilters(options: [.redEye: false]) {
                filter.setValue(output, forKey: kCIInputImageKey)
                if let result = filter.outputImage { output = result }
            }
        }
        if adjustments.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = output
            filter.ev = Float(adjustments.exposure)
            output = filter.outputImage ?? output
        }
        if adjustments.contrast != 1 || adjustments.saturation != 1 {
            let filter = CIFilter.colorControls()
            filter.inputImage = output
            filter.contrast = Float(adjustments.contrast)
            filter.saturation = Float(adjustments.saturation)
            filter.brightness = 0
            output = filter.outputImage ?? output
        }
        if adjustments.warmth != 0 {
            // Cible plus basse = image plus chaude.
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = output
            filter.neutral = CIVector(x: 6500, y: 0)
            filter.targetNeutral = CIVector(x: 6500 - adjustments.warmth * 2500, y: 0)
            output = filter.outputImage ?? output
        }
        if adjustments.sharpness > 0 {
            let filter = CIFilter.sharpenLuminance()
            filter.inputImage = output
            filter.sharpness = Float(adjustments.sharpness * 1.5)
            filter.radius = 1.5
            output = filter.outputImage ?? output
        }
        if adjustments.mono {
            let filter = CIFilter.photoEffectMono()
            filter.inputImage = output
            output = filter.outputImage ?? output
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? srgb
        return context.createCGImage(output.cropped(to: input.extent), from: input.extent, format: .RGBA8, colorSpace: space)
    }
}

// MARK: - Détection des infos sensibles

enum SensitiveDetector {
    private static let patterns: [NSRegularExpression] = [
        #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}(?:\s?[A-Z0-9]{1,4})?\b"#,                              // IBAN
        #"\b(?:\d{4}[ -]?){3}\d{1,4}\b"#,                                                               // carte bancaire
        #"\b[12]\s?\d{2}\s?(?:0[1-9]|1[0-2])\s?(?:\d{2}|2[AB])\s?\d{3}\s?\d{3}(?:\s?\d{2})?\b"#,         // n° de sécurité sociale
        #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,                                                      // e-mail
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Rectangles normalisés (0…1, origine en bas à gauche) des e-mails, téléphones, adresses, IBAN, cartes…
    static func detect(in image: CGImage) throws -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["fr-FR", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        let types: NSTextCheckingResult.CheckingType = [.phoneNumber, .link, .address]
        let detector = try NSDataDetector(types: types.rawValue)
        var boxes: [CGRect] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let string = candidate.string
            let whole = NSRange(string.startIndex..., in: string)
            var ranges = detector.matches(in: string, range: whole)
                .filter { $0.resultType != .link || $0.url?.scheme == "mailto" }
                .map(\.range)
            for pattern in patterns { ranges += pattern.matches(in: string, range: whole).map(\.range) }
            for range in ranges {
                guard let swiftRange = Range(range, in: string),
                      let box = try? candidate.boundingBox(for: swiftRange) else { continue }
                boxes.append(box.boundingBox)
            }
        }
        return boxes
    }
}

// MARK: - Export

enum EditorExport {
    static func exportImage(url: URL, state: EditState) throws -> URL {
        let loaded = try ImageKit.load(url)
        var image = loaded.image
        if !state.adjust.isNeutral, let adjusted = Adjuster.apply(state.adjust, to: image) { image = adjusted }
        let width = image.width, height = image.height
        let redactions = state.redactions[0] ?? []
        let shapes = state.shapes[0] ?? []

        if !redactions.isEmpty || !shapes.isEmpty {
            guard let context = ImageKit.context(width: width, height: height, like: image) else {
                throw RondError.failed("Mémoire insuffisante")
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            for redaction in redactions {
                ShapeRenderer.drawRedaction(redaction, source: image, sourceScale: 1, in: context)
            }
            for shape in shapes { ShapeRenderer.draw(shape, in: context) }
            guard let composed = context.makeImage() else { throw RondError.failed("Mémoire insuffisante") }
            image = composed
        }

        if state.crop != nil {
            let rect = state.cropRect(in: CGSize(width: width, height: height)).integral
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !rect.isEmpty,
                  let cropped = image.cropping(to: CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY,
                                                          width: rect.width, height: rect.height)) else {
                throw RondError.failed("Cadre de recadrage invalide")
            }
            image = cropped
        }

        let target = ImageKit.sameFormat(as: loaded, url: url)
        let out = Paths.output(for: url, ext: target.ext, tag: state.tag)
        // Une image caviardée ne garde pas ses métadonnées (position GPS, appareil…).
        try ImageKit.write(image, to: out, type: target.type, quality: 0.92,
                           metadata: ImageKit.metadata(from: loaded.properties, keep: redactions.isEmpty))
        return out
    }

    /// Réécrit le PDF page par page. Le texte reste du texte, sauf sur les pages caviardées :
    /// elles deviennent des images, pour que rien ne subsiste sous les zones masquées.
    static func exportPDF(url: URL, state: EditState) throws -> URL {
        let document = try PDFConverter.open(url)
        let out = Paths.output(for: url, ext: "pdf", tag: state.tag)
        guard let context = CGContext(out as CFURL, mediaBox: nil, nil) else {
            throw RondError.failed("Impossible de créer le PDF")
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let size = PDFConverter.displaySize(page)
            let crop = state.cropRect(in: size)
            var box = CGRect(origin: .zero, size: crop.size)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            context.saveGState()
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.clip(to: crop)

            let redactions = state.redactions[index] ?? []
            if redactions.isEmpty {
                page.draw(with: .mediaBox, to: context)
            } else {
                let dpi: CGFloat = 220, scale = dpi / 72
                guard let raster = PDFConverter.render(page, dpi: dpi),
                      let flat = ImageKit.context(width: raster.width, height: raster.height, like: raster) else {
                    throw RondError.failed("Rendu de la page \(index + 1) impossible")
                }
                flat.draw(raster, in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height))
                flat.scaleBy(x: scale, y: scale)
                for redaction in redactions {
                    ShapeRenderer.drawRedaction(redaction, source: raster, sourceScale: scale, in: flat)
                }
                guard let flattened = flat.makeImage() else { throw RondError.failed("Mémoire insuffisante") }
                context.interpolationQuality = .high
                context.draw(flattened, in: CGRect(origin: .zero, size: size))
            }
            for shape in state.shapes[index] ?? [] { ShapeRenderer.draw(shape, in: context) }
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return out
    }
}
