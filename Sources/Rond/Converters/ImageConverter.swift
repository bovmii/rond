import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Lecture / écriture d'images

enum ImageKit {
    struct Loaded {
        let image: CGImage
        let properties: [CFString: Any]
        let typeIdentifier: String?
    }

    /// Charge l'image en appliquant l'orientation EXIF (la photo est toujours « à l'endroit »).
    static func load(_ url: URL) throws -> Loaded {
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           CGImageSourceGetCount(source) > 0 {
            let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
            let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            var image: CGImage?
            if width > 0 && height > 0 {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            if image == nil { image = CGImageSourceCreateImageAtIndex(source, 0, nil) }
            if let image {
                return Loaded(image: image, properties: props, typeIdentifier: CGImageSourceGetType(source) as String?)
            }
        }
        if let nsImage = NSImage(contentsOf: url) {
            var rect = NSRect(origin: .zero, size: nsImage.size)
            if let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                return Loaded(image: cg, properties: [:], typeIdentifier: nil)
            }
        }
        throw RondError.unreadable(url.lastPathComponent)
    }

    /// Métadonnées à recopier (EXIF, GPS…), orientation remise à 1 puisque l'image est déjà redressée.
    static func metadata(from props: [CFString: Any], keep: Bool) -> [CFString: Any] {
        var meta: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if let dpi = props[kCGImagePropertyDPIWidth] { meta[kCGImagePropertyDPIWidth] = dpi }
        if let dpi = props[kCGImagePropertyDPIHeight] { meta[kCGImagePropertyDPIHeight] = dpi }
        guard keep else { return meta }
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
            if let value = props[key] { meta[key] = value }
        }
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            meta[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        return meta
    }

    static func write(_ image: CGImage, to url: URL, type: UTType, quality: Double? = nil,
                      metadata: [CFString: Any] = [kCGImagePropertyOrientation: 1]) throws {
        var output = image
        if (type == .jpeg || type == .bmp), hasAlpha(output) { output = try flatten(output) }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw RondError.unsupported(type.preferredFilenameExtension?.uppercased() ?? type.identifier)
        }
        var props = metadata
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, output, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw RondError.failed("Impossible d'écrire « \(url.lastPathComponent) »")
        }
    }

    static func writeWebP(_ image: CGImage, to url: URL) throws {
        guard let cwebp = ExternalTools.cwebp else { throw RondError.needsTool("webp") }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("rond-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        try write(image, to: temp, type: .png)
        try Shell.run(cwebp, ["-quiet", "-q", "85", "-alpha_q", "100", temp.path, "-o", url.path])
    }

    static func writePDF(_ loaded: Loaded, to url: URL) throws {
        let dpi = (loaded.properties[kCGImagePropertyDPIWidth] as? Double) ?? 72
        let scale = 72 / max(dpi, 1)
        var box = CGRect(x: 0, y: 0, width: Double(loaded.image.width) * scale, height: Double(loaded.image.height) * scale)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw RondError.failed("Impossible de créer le PDF")
        }
        context.beginPDFPage(nil)
        context.interpolationQuality = .high
        context.draw(loaded.image, in: box)
        context.endPDFPage()
        context.closePDF()
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// Vrai si au moins un pixel n'est pas totalement opaque.
    static func hasTransparentPixels(_ image: CGImage) -> Bool {
        guard hasAlpha(image) else { return false }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var index = 3
        let count = width * height * 4
        while index < count {
            if bytes[index] < 255 { return true }
            index += 4
        }
        return false
    }

    static func context(width: Int, height: Int, like image: CGImage?, alpha: Bool = true) -> CGContext? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var space = image?.colorSpace ?? srgb
        if space.model != .rgb { space = srgb }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let make = { (space: CGColorSpace) in
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        }
        let context = make(space) ?? make(srgb)
        context?.interpolationQuality = .high
        return context
    }

    static func flatten(_ image: CGImage, background: CGColor = CGColor(gray: 1, alpha: 1)) throws -> CGImage {
        guard let context = context(width: image.width, height: image.height, like: image, alpha: false) else {
            throw RondError.failed("Mémoire insuffisante")
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background)
        context.fill(rect)
        context.draw(image, in: rect)
        guard let result = context.makeImage() else { throw RondError.failed("Mémoire insuffisante") }
        return result
    }

    static func scaled(_ image: CGImage, factor: CGFloat) throws -> CGImage {
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = context(width: width, height: height, like: image) else { throw RondError.failed("Mémoire insuffisante") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw RondError.failed("Mémoire insuffisante") }
        return result
    }

    /// Rotation de 90° dans le sens des aiguilles d'une montre.
    static func rotatedClockwise(_ image: CGImage) throws -> CGImage {
        let width = image.width, height = image.height
        guard let context = context(width: height, height: width, like: image) else { throw RondError.failed("Mémoire insuffisante") }
        context.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(width)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw RondError.failed("Mémoire insuffisante") }
        return result
    }

    /// Même format que la source si ImageIO sait l'écrire, sinon PNG.
    static func sameFormat(as loaded: Loaded, url: URL) -> (type: UTType, ext: String) {
        let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        if let id = loaded.typeIdentifier, writable.contains(id), let type = UTType(id), !type.conforms(to: .pdf) {
            let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "png") : url.pathExtension
            return (type, ext)
        }
        return (.png, "png")
    }
}

// MARK: - Conversions et outils image

enum ImageConverter {
    static func convert(_ url: URL, to format: Format) throws -> URL {
        let loaded = try ImageKit.load(url)
        let out = Paths.output(for: url, ext: format.ext)
        switch format {
        case .pdf:
            try ImageKit.writePDF(loaded, to: out)
        case .webp:
            try ImageKit.writeWebP(loaded.image, to: out)
        default:
            guard let type = format.imageType else { throw RondError.unsupported(format.label) }
            try ImageKit.write(loaded.image, to: out, type: type,
                               quality: format.isLossy ? 0.88 : nil,
                               metadata: ImageKit.metadata(from: loaded.properties, keep: true))
        }
        return out
    }

    static func compress(_ url: URL) throws -> URL {
        let loaded = try ImageKit.load(url)
        var image = loaded.image
        let longest = max(image.width, image.height)
        if longest > 2560 { image = try ImageKit.scaled(image, factor: 2560 / CGFloat(longest)) }
        let keepsTransparency = ImageKit.hasTransparentPixels(image)
        let type: UTType = keepsTransparency ? .heic : .jpeg
        let out = Paths.output(for: url, ext: keepsTransparency ? "heic" : "jpg", tag: "compressé")
        try ImageKit.write(image, to: out, type: type, quality: keepsTransparency ? 0.6 : 0.72,
                           metadata: ImageKit.metadata(from: loaded.properties, keep: true))
        return out
    }

    static func resize(_ url: URL, factor: CGFloat) throws -> URL {
        let loaded = try ImageKit.load(url)
        let image = try ImageKit.scaled(loaded.image, factor: factor)
        let target = ImageKit.sameFormat(as: loaded, url: url)
        let out = Paths.output(for: url, ext: target.ext, tag: "\(Int(factor * 100)) %")
        try ImageKit.write(image, to: out, type: target.type, quality: 0.9,
                           metadata: ImageKit.metadata(from: loaded.properties, keep: true))
        return out
    }

    static func rotate(_ url: URL) throws -> URL {
        let loaded = try ImageKit.load(url)
        let image = try ImageKit.rotatedClockwise(loaded.image)
        let target = ImageKit.sameFormat(as: loaded, url: url)
        let out = Paths.output(for: url, ext: target.ext, tag: "pivoté")
        try ImageKit.write(image, to: out, type: target.type, quality: 0.92,
                           metadata: ImageKit.metadata(from: loaded.properties, keep: true))
        return out
    }

    static func stripMetadata(_ url: URL) throws -> URL {
        let loaded = try ImageKit.load(url)
        let target = ImageKit.sameFormat(as: loaded, url: url)
        let out = Paths.output(for: url, ext: target.ext, tag: "sans métadonnées")
        try ImageKit.write(loaded.image, to: out, type: target.type, quality: 0.92,
                           metadata: ImageKit.metadata(from: loaded.properties, keep: false))
        return out
    }

    /// Détourage du sujet principal (Vision, entièrement local).
    static func removeBackground(_ url: URL) throws -> URL {
        let loaded = try ImageKit.load(url)
        let handler = VNImageRequestHandler(cgImage: loaded.image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw RondError.failed("Aucun sujet détecté dans l'image")
        }
        let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                         croppedToInstancesExtent: false)
        let ciImage = CIImage(cvPixelBuffer: buffer)
        var space = loaded.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if space.model != .rgb { space = CGColorSpace(name: CGColorSpace.sRGB)! }
        guard let cutout = CIContext().createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: space) else {
            throw RondError.failed("Détourage impossible")
        }
        let out = Paths.output(for: url, ext: "png", tag: "détouré")
        try ImageKit.write(cutout, to: out, type: .png)
        return out
    }

    static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["fr-FR", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    static func ocr(_ url: URL) throws -> String {
        try recognizeText(in: ImageKit.load(url).image)
    }
}
