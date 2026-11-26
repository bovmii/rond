import Foundation
import UniformTypeIdentifiers

// MARK: - Formats de sortie

enum Format: String, CaseIterable, Sendable {
    case png, jpg, heic, webp, avif, tiff, gif, bmp, pdf
    case txt, rtf, docx, doc, odt, html
    case m4a, mp3, wav, aiff, flac, ogg
    case mp4, mov, m4v, webm

    var ext: String { rawValue }
    var label: String { rawValue.uppercased() }

    /// Type ImageIO pour les formats d'image matriciels.
    var imageType: UTType? {
        switch self {
        case .png: return .png
        case .jpg: return .jpeg
        case .heic: return .heic
        case .webp: return .webP
        case .avif: return UTType("public.avif")
        case .tiff: return .tiff
        case .gif: return .gif
        case .bmp: return .bmp
        default: return nil
        }
    }

    var isRasterImage: Bool { imageType != nil }
    var isLossy: Bool { [.jpg, .heic, .avif, .webp].contains(self) }

    /// Le format peut-il être produit sur ce Mac ?
    var isAvailable: Bool {
        switch self {
        case .webp: return ExternalTools.cwebp != nil
        case .mp3, .ogg, .webm: return ExternalTools.ffmpeg != nil
        default: return true
        }
    }

    /// Extension normalisée, pour ne pas proposer « JPG » à un fichier .jpeg.
    static func normalized(ext: String) -> String {
        switch ext.lowercased() {
        case "jpeg", "jpe": return "jpg"
        case "tif": return "tiff"
        case "htm": return "html"
        case "aif", "aifc": return "aiff"
        case "heif": return "heic"
        default: return ext.lowercased()
        }
    }
}

// MARK: - Outils

enum Tool: String, CaseIterable, Sendable {
    case crop, annotate, redact, adjust
    case compress, resize, rotate, removeBackground, extractText, addBackground, stripMetadata, merge, zip, airdrop, copyPath

    /// Outils qui ouvrent l'éditeur plutôt que de produire un fichier directement.
    var editorMode: EditorMode? {
        switch self {
        case .crop: return .crop
        case .annotate: return .annotate
        case .redact: return .redact
        case .adjust: return .adjust
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .crop: return "Rogner"
        case .annotate: return "Annoter"
        case .redact: return "Caviarder"
        case .adjust: return "Retoucher"
        case .compress: return "Compresser"
        case .resize: return "Réduire"
        case .rotate: return "Pivoter"
        case .removeBackground: return "Détourer"
        case .extractText: return "Texte"
        case .addBackground: return "Fond"
        case .stripMetadata: return "Métadonnées"
        case .merge: return "Fusionner"
        case .zip: return "Zip"
        case .airdrop: return "AirDrop"
        case .copyPath: return "Chemin"
        }
    }

    var subtitle: String {
        switch self {
        case .crop: return "recadrer"
        case .annotate: return "dessiner, écrire"
        case .redact: return "masquer"
        case .adjust: return "lumière, couleurs"
        case .compress: return "réduire le poids"
        case .resize: return "taille ÷ 2"
        case .rotate: return "90° horaire"
        case .removeBackground: return "PNG transparent"
        case .extractText: return "copier le texte"
        case .addBackground: return "marges et ombre"
        case .stripMetadata: return "les supprimer"
        case .merge: return "un seul PDF"
        case .zip: return "archiver"
        case .airdrop: return "partager"
        case .copyPath: return "copier le chemin"
        }
    }

    var symbol: String {
        switch self {
        case .crop: return "crop"
        case .annotate: return "scribble.variable"
        case .redact: return "eye.slash"
        case .adjust: return "slider.horizontal.3"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .resize: return "square.resize.down"
        case .rotate: return "rotate.right"
        case .removeBackground: return "scissors"
        case .extractText: return "text.viewfinder"
        case .addBackground: return "photo.on.rectangle"
        case .stripMetadata: return "tag.slash"
        case .merge: return "doc.on.doc"
        case .zip: return "doc.zipper"
        case .airdrop: return "dot.radiowaves.left.and.right"
        case .copyPath: return "link"
        }
    }

    var progressText: String {
        switch self {
        case .crop, .annotate, .redact, .adjust: return "Ouverture…"
        case .compress: return "Compression…"
        case .resize: return "Redimensionnement…"
        case .rotate: return "Rotation…"
        case .removeBackground: return "Détourage…"
        case .extractText: return "Lecture du texte…"
        case .addBackground: return "Préparation…"
        case .stripMetadata: return "Suppression des métadonnées…"
        case .merge: return "Fusion…"
        case .zip: return "Archivage…"
        case .airdrop: return "AirDrop…"
        case .copyPath: return "Copie…"
        }
    }
}

enum RondAction: Hashable, Sendable {
    case convert(Format)
    case tool(Tool)
}

// MARK: - Types de fichiers

enum FileKind: Sendable {
    case image, pdf, document, audio, video, other

    static func of(_ url: URL) -> FileKind {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
            ?? .data
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        let documentTypes: [UTType] = [.rtf, .rtfd, .flatRTFD, .html, .webArchive, .text]
            + ["org.openxmlformats.wordprocessingml.document",
               "com.microsoft.word.doc",
               "org.oasis-open.opendocument.text"].compactMap { UTType($0) }
        if documentTypes.contains(where: { type.conforms(to: $0) }) { return .document }
        return .other
    }
}

// MARK: - Contenu du cercle

struct RingItem {
    let action: RondAction
    let title: String
    let symbol: String?
    let subtitle: String?
}

/// Anneau intérieur : formats de conversion. Anneau extérieur : outils et actions.
/// (Sans format possible, tout va dans un seul anneau.)
struct RingModel {
    var urls: [URL]
    var kind: FileKind
    var sourceLabel: String
    var inner: [RingItem]
    var outer: [RingItem]

    static let empty = RingModel(urls: [], kind: .other, sourceLabel: "", inner: [], outer: [])

    var isEmpty: Bool { inner.isEmpty && outer.isEmpty }
}

enum RingCatalog {
    static func model(for urls: [URL]) -> RingModel {
        guard let first = urls.first else { return .empty }
        let kind = FileKind.of(first)
        let source = Format.normalized(ext: first.pathExtension)
        var formats: [Format]
        var tools: [Tool]
        var actions: [Tool] = []

        switch kind {
        case .image:
            formats = [.png, .jpg, .heic, .webp, .pdf, .avif, .tiff, .gif, .bmp]
            tools = [.crop, .annotate, .redact, .adjust, .addBackground, .removeBackground, .compress, .extractText]
            actions = [.resize, .rotate, .stripMetadata, .zip, .airdrop, .copyPath]
        case .pdf:
            formats = [.png, .jpg, .docx, .txt, .heic, .rtf, .tiff, .html]
            tools = [.crop, .annotate, .redact, .addBackground, .compress, .extractText]
                + (urls.count > 1 ? [.merge] : [])
            actions = [.rotate, .stripMetadata, .zip, .airdrop, .copyPath]
        case .document:
            formats = [.pdf, .docx, .txt, .rtf, .html, .odt, .doc]
            tools = [.extractText, .zip, .airdrop, .copyPath]
        case .audio:
            formats = [.m4a, .mp3, .wav, .aiff, .flac, .ogg]
            tools = [.compress, .zip, .airdrop, .copyPath]
        case .video:
            formats = [.mp4, .mov, .gif, .m4a, .mp3, .webm, .m4v]
            tools = [.compress, .zip, .airdrop, .copyPath]
        case .other:
            formats = []
            tools = [.zip, .airdrop, .copyPath]
        }

        formats = formats.filter { format in
            guard format.ext != source, format.isAvailable else { return false }
            if kind == .video && format == .gif { return ExternalTools.ffmpeg != nil }
            return true
        }

        let label: String
        if urls.count > 1 {
            label = "\(urls.count) fichiers"
        } else if !first.pathExtension.isEmpty && first.pathExtension.count <= 5 {
            label = first.pathExtension.uppercased()
        } else {
            label = kind == .other ? "Fichier" : first.pathExtension.uppercased()
        }

        let formatItems = formats.map { RingItem(action: .convert($0), title: $0.label, symbol: nil, subtitle: nil) }
        let toolItems = (tools + actions).map {
            RingItem(action: .tool($0), title: $0.title, symbol: $0.symbol, subtitle: $0.subtitle)
        }
        return RingModel(
            urls: urls,
            kind: kind,
            sourceLabel: label,
            inner: formatItems.isEmpty ? toolItems : formatItems,
            outer: formatItems.isEmpty ? [] : toolItems
        )
    }
}

// MARK: - Erreurs

enum RondError: LocalizedError {
    case unreadable(String)
    case unsupported(String)
    case failed(String)
    case needsTool(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "Impossible de lire « \(name) »"
        case .unsupported(let what): return "Non pris en charge : \(what)"
        case .failed(let message): return message
        case .needsTool(let tool): return "Il faut installer \(tool) (brew install \(tool))"
        }
    }
}

// MARK: - Fichiers de sortie

enum Paths {
    /// « photo.heic » → « photo.png », ou « photo (compressé).jpg » avec un tag. Jamais d'écrasement.
    static func output(for source: URL, ext: String, tag: String? = nil) -> URL {
        var base = source.deletingPathExtension().lastPathComponent
        if let tag { base += " (\(tag))" }
        return unique(source.deletingLastPathComponent().appendingPathComponent(base).appendingPathExtension(ext))
    }

    static func folder(for source: URL, tag: String) -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + " (\(tag))"
        var candidate = dir.appendingPathComponent(base, isDirectory: true)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) \(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }

    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while true {
            var candidate = dir.appendingPathComponent("\(base) \(index)")
            if !ext.isEmpty { candidate.appendPathExtension(ext) }
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    static func human(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Outils externes (Homebrew, facultatifs)

enum ExternalTools {
    static let ffmpeg: String? = find("ffmpeg")
    static let cwebp: String? = find("cwebp")

    private static func find(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}

enum Shell {
    static func run(_ executable: String, _ arguments: [String], cwd: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let lastLine = String(decoding: data, as: UTF8.self)
                .split(separator: "\n").last.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let name = (executable as NSString).lastPathComponent
            throw RondError.failed(lastLine.isEmpty ? "\(name) a échoué" : "\(name) : \(lastLine)")
        }
    }

    static func runAsync(_ executable: String, _ arguments: [String], cwd: URL? = nil) async throws {
        try await background { try run(executable, arguments, cwd: cwd) }
    }
}

/// Exécute un travail lourd hors du fil principal.
func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated, operation: work).value
}
