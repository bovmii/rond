import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PDFConverter {
    static func open(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw RondError.unreadable(url.lastPathComponent) }
        if document.isLocked { throw RondError.failed("Ce PDF est protégé par un mot de passe") }
        return document
    }

    /// Taille de la page telle qu'on la voit (rotation appliquée), en points.
    static func displaySize(_ page: PDFPage) -> CGSize {
        let size = page.bounds(for: .mediaBox).size
        return page.rotation % 180 != 0 ? CGSize(width: size.height, height: size.width) : size
    }

    /// Rendu d'une page sur fond blanc, rotation de la page comprise.
    static func render(_ page: PDFPage, dpi: CGFloat = 200) -> CGImage? {
        let size = displaySize(page)
        let scale = dpi / 72
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    /// PDF → images. Une page : un fichier. Plusieurs pages : un dossier (ou un TIFF multipage).
    static func toImages(_ url: URL, format: Format) throws -> URL {
        let document = try open(url)
        let count = document.pageCount
        guard count > 0 else { throw RondError.failed("Ce PDF ne contient aucune page") }
        let dpi: CGFloat = 200
        let meta: [CFString: Any] = [kCGImagePropertyOrientation: 1, kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]

        func write(_ image: CGImage, to out: URL) throws {
            if format == .webp {
                try ImageKit.writeWebP(image, to: out)
            } else if let type = format.imageType {
                try ImageKit.write(image, to: out, type: type, quality: format.isLossy ? 0.88 : nil, metadata: meta)
            } else {
                throw RondError.unsupported(format.label)
            }
        }

        if count == 1 {
            guard let page = document.page(at: 0), let image = render(page, dpi: dpi) else {
                throw RondError.failed("Rendu de la page impossible")
            }
            let out = Paths.output(for: url, ext: format.ext)
            try write(image, to: out)
            return out
        }

        if format == .tiff {
            let out = Paths.output(for: url, ext: "tiff")
            guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.tiff.identifier as CFString, count, nil) else {
                throw RondError.failed("Impossible de créer le TIFF")
            }
            for index in 0..<count {
                try autoreleasepool {
                    guard let page = document.page(at: index), let image = render(page, dpi: dpi) else {
                        throw RondError.failed("Rendu de la page \(index + 1) impossible")
                    }
                    CGImageDestinationAddImage(destination, image, meta as CFDictionary)
                }
            }
            guard CGImageDestinationFinalize(destination) else { throw RondError.failed("Écriture du TIFF impossible") }
            return out
        }

        let folder = Paths.folder(for: url, tag: format.label)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent
        let digits = String(count).count
        for index in 0..<count {
            try autoreleasepool {
                guard let page = document.page(at: index), let image = render(page, dpi: dpi) else {
                    throw RondError.failed("Rendu de la page \(index + 1) impossible")
                }
                let number = String(format: "%0\(digits)d", index + 1)
                try write(image, to: folder.appendingPathComponent("\(base) - page \(number)").appendingPathExtension(format.ext))
            }
        }
        return folder
    }

    /// PDF → TXT / DOCX / RTF / HTML. Si le PDF est scanné (sans texte), on passe par l'OCR.
    @MainActor
    static func toDocument(_ url: URL, format: Format) async throws -> URL {
        let document = try open(url)
        let combined = NSMutableAttributedString()
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            if let attributed = page.attributedString {
                combined.append(attributed)
            } else if let string = page.string {
                combined.append(NSAttributedString(string: string))
            }
            if index < document.pageCount - 1 { combined.append(NSAttributedString(string: "\n\n")) }
        }
        if combined.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = try await ocrText(url)
            guard !text.isEmpty else { throw RondError.failed("Aucun texte trouvé dans ce PDF") }
            combined.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
            ]))
        }
        let out = Paths.output(for: url, ext: format.ext)
        try DocumentConverter.write(combined, to: out, format: format)
        return out
    }

    static func text(_ url: URL) async throws -> String {
        let value = try await background { () throws -> String in try open(url).string ?? "" }
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        return try await ocrText(url)
    }

    static func ocrText(_ url: URL) async throws -> String {
        try await background {
            let document = try open(url)
            var parts: [String] = []
            for index in 0..<document.pageCount {
                try autoreleasepool {
                    if let page = document.page(at: index), let image = render(page, dpi: 220) {
                        parts.append(try ImageConverter.recognizeText(in: image))
                    }
                }
            }
            return parts.joined(separator: "\n\n")
        }
    }

    static func compress(_ url: URL) throws -> URL {
        let document = try open(url)
        let out = Paths.output(for: url, ext: "pdf", tag: "compressé")
        let ok = document.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
        guard ok else { throw RondError.failed("Compression du PDF impossible") }
        return out
    }

    static func rotate(_ url: URL) throws -> URL {
        let document = try open(url)
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) { page.rotation = (page.rotation + 90) % 360 }
        }
        let out = Paths.output(for: url, ext: "pdf", tag: "pivoté")
        guard document.write(to: out) else { throw RondError.failed("Écriture du PDF impossible") }
        return out
    }

    static func stripMetadata(_ url: URL) throws -> URL {
        let document = try open(url)
        document.documentAttributes = [:]
        let out = Paths.output(for: url, ext: "pdf", tag: "sans métadonnées")
        guard document.write(to: out) else { throw RondError.failed("Écriture du PDF impossible") }
        return out
    }

    static func merge(_ urls: [URL]) throws -> URL {
        let pdfs = urls.filter { FileKind.of($0) == .pdf }
        guard pdfs.count >= 2 else { throw RondError.failed("Glisse au moins deux PDF pour les fusionner") }
        let sources = try pdfs.map(open)
        let result = PDFDocument()
        for source in sources {
            for index in 0..<source.pageCount {
                if let page = source.page(at: index)?.copy() as? PDFPage {
                    result.insert(page, at: result.pageCount)
                }
            }
        }
        let out = Paths.output(for: pdfs[0], ext: "pdf", tag: "fusionné")
        guard result.write(to: out) else { throw RondError.failed("Écriture du PDF impossible") }
        return out
    }
}
