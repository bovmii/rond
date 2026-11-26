import AppKit

/// Documents texte : DOCX, DOC, ODT, RTF, HTML, TXT, Markdown… (AppKit, sur le fil principal).
@MainActor
enum DocumentConverter {
    private static let plainExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "csv", "tsv", "log", "json", "xml", "yaml", "yml",
        "swift", "py", "js", "ts", "c", "h", "m", "sh", "css",
    ]
    private static let codeExtensions: Set<String> = [
        "csv", "tsv", "log", "json", "xml", "yaml", "yml", "swift", "py", "js", "ts", "c", "h", "m", "sh", "css",
    ]

    static func read(_ url: URL) throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased()
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let isPlain = plainExtensions.contains(ext)
            || (type.map { $0.conforms(to: .plainText) && !$0.conforms(to: .html) } ?? false)
        if isPlain {
            var encoding = String.Encoding.utf8
            let text: String
            if let decoded = try? String(contentsOf: url, usedEncoding: &encoding) {
                text = decoded
            } else {
                text = try String(contentsOf: url, encoding: .isoLatin1)
            }
            let font = codeExtensions.contains(ext)
                ? NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
                : NSFont.systemFont(ofSize: 12)
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        }
        do {
            return try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        } catch {
            throw RondError.unreadable(url.lastPathComponent)
        }
    }

    static func convert(_ url: URL, to format: Format) throws -> URL {
        let attributed = try read(url)
        let out = Paths.output(for: url, ext: format.ext)
        try write(attributed, to: out, format: format)
        return out
    }

    static func write(_ attributed: NSAttributedString, to url: URL, format: Format) throws {
        switch format {
        case .pdf:
            try renderPDF(attributed, to: url)
        case .txt:
            try attributed.string.write(to: url, atomically: true, encoding: .utf8)
        case .rtf, .docx, .doc, .odt, .html:
            let type: NSAttributedString.DocumentType
            switch format {
            case .rtf: type = .rtf
            case .docx: type = .officeOpenXML
            case .doc: type = .docFormat
            case .odt: type = .openDocument
            default: type = .html
            }
            var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: type]
            if format == .html { attributes[.characterEncoding] = String.Encoding.utf8.rawValue }
            let data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: attributes)
            try data.write(to: url, options: .atomic)
        default:
            throw RondError.unsupported(format.label)
        }
    }

    /// Mise en page A4 avec TextKit (images et tableaux compris).
    static func renderPDF(_ attributed: NSAttributedString, to url: URL) throws {
        let page = CGSize(width: 595.28, height: 841.89)
        let margin: CGFloat = 56
        let contentSize = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)

        let storage = NSTextStorage(attributedString: attributed)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        while containers.count < 5000 {
            let container = NSTextContainer(size: contentSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            containers.append(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 || NSMaxRange(range) >= layout.numberOfGlyphs { break }
        }

        var mediaBox = CGRect(origin: .zero, size: page)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw RondError.failed("Impossible de créer le PDF")
        }
        let appearance = NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
            for container in containers {
                context.beginPDFPage(nil)
                context.saveGState()
                context.translateBy(x: 0, y: page.height)
                context.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                let range = layout.glyphRange(for: container)
                let origin = CGPoint(x: margin, y: margin)
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
                NSGraphicsContext.restoreGraphicsState()
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()
    }
}
