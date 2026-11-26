import AppKit

struct Outcome {
    var outputs: [URL] = []
    var notes: [String] = []
    var failures: [String] = []
    var text: String?
    var custom: String?

    var summary: String {
        if let custom { return custom }
        var parts = [outputs.count == 1 ? "\(outputs[0].lastPathComponent) créé" : "\(outputs.count) fichiers créés"]
        parts += notes
        if !failures.isEmpty { parts.append("\(failures.count) échec" + (failures.count > 1 ? "s" : "")) }
        return parts.joined(separator: " · ")
    }
}

/// Exécute l'action choisie dans le cercle sur les fichiers déposés.
@MainActor
enum ActionRunner {
    /// En mode ligne de commande, on ne touche pas au presse-papiers.
    static var usesPasteboard = true

    static func run(_ action: RondAction, urls: [URL]) {
        guard !urls.isEmpty else { return }
        if case .tool(let tool) = action, let mode = tool.editorMode {
            Editor.open(urls[0], mode: mode)
            return
        }
        switch action {
        case .tool(.addBackground):
            BackgroundEditor.open(urls[0])
            return
        case .tool(.airdrop):
            NSApp.activate(ignoringOtherApps: true)
            if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
                service.perform(withItems: urls)
            } else {
                Toast.failure("AirDrop n'est pas disponible")
            }
            return
        case .tool(.copyPath):
            copy(urls.map(\.path).joined(separator: "\n"))
            Toast.success(urls.count > 1 ? "\(urls.count) chemins copiés" : "Chemin copié")
            return
        default:
            break
        }

        switch action {
        case .convert(let format): Toast.progress("Conversion en \(format.label)…")
        case .tool(let tool): Toast.progress(tool.progressText)
        }
        Task { @MainActor in
            do {
                let outcome = try await perform(action, urls)
                Toast.success(outcome.summary, outputs: outcome.outputs)
            } catch {
                Toast.failure(error.localizedDescription)
            }
        }
    }

    static func perform(_ action: RondAction, _ urls: [URL]) async throws -> Outcome {
        var outcome = Outcome()
        switch action {
        case .tool(.merge):
            let merged = try await background { try PDFConverter.merge(urls) }
            outcome.outputs = [merged]
            return outcome
        case .tool(.zip):
            outcome.outputs = [try await Archiver.zip(urls)]
            return outcome
        case .tool(.extractText):
            var parts: [String] = []
            for url in urls {
                do { parts.append(try await extractText(url)) } catch {
                    if urls.count == 1 { throw error }
                    outcome.failures.append(url.lastPathComponent)
                }
            }
            let text = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw RondError.failed("Aucun texte trouvé") }
            if usesPasteboard { copy(text) }
            let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            outcome.text = text
            outcome.custom = "Texte copié · \(words) mot" + (words > 1 ? "s" : "")
            return outcome
        default:
            break
        }

        for url in urls {
            do {
                let (outputs, note) = try await performOne(action, url)
                outcome.outputs += outputs
                if let note { outcome.notes.append(note) }
            } catch {
                if urls.count == 1 { throw error }
                outcome.failures.append("\(url.lastPathComponent) : \(error.localizedDescription)")
            }
        }
        if outcome.outputs.isEmpty {
            throw RondError.failed(outcome.failures.first ?? "Rien à faire")
        }
        if urls.count > 1 { outcome.notes.removeAll() }
        return outcome
    }

    private static func performOne(_ action: RondAction, _ url: URL) async throws -> ([URL], String?) {
        let kind = FileKind.of(url)
        switch action {
        case .convert(let format):
            switch kind {
            case .image:
                return ([try await background { try ImageConverter.convert(url, to: format) }], nil)
            case .pdf:
                if format.isRasterImage {
                    return ([try await background { try PDFConverter.toImages(url, format: format) }], nil)
                }
                return ([try await PDFConverter.toDocument(url, format: format)], nil)
            case .document:
                return ([try DocumentConverter.convert(url, to: format)], nil)
            case .audio:
                return ([try await MediaConverter.audio(url, to: format)], nil)
            case .video:
                return ([try await MediaConverter.video(url, to: format)], nil)
            case .other:
                throw RondError.unsupported(url.pathExtension.isEmpty ? url.lastPathComponent : url.pathExtension.uppercased())
            }

        case .tool(let tool):
            switch (tool, kind) {
            case (.compress, .image):
                return try savings(url, try await background { try ImageConverter.compress(url) })
            case (.compress, .pdf):
                return try savings(url, try await background { try PDFConverter.compress(url) })
            case (.compress, .video):
                return try savings(url, try await MediaConverter.compressVideo(url))
            case (.compress, .audio):
                return try savings(url, try await MediaConverter.compressAudio(url))
            case (.resize, .image):
                return ([try await background { try ImageConverter.resize(url, factor: 0.5) }], nil)
            case (.rotate, .image):
                return ([try await background { try ImageConverter.rotate(url) }], nil)
            case (.rotate, .pdf):
                return ([try await background { try PDFConverter.rotate(url) }], nil)
            case (.removeBackground, .image):
                return ([try await background { try ImageConverter.removeBackground(url) }], nil)
            case (.stripMetadata, .image):
                return ([try await background { try ImageConverter.stripMetadata(url) }], nil)
            case (.stripMetadata, .pdf):
                return ([try await background { try PDFConverter.stripMetadata(url) }], nil)
            default:
                throw RondError.unsupported("\(tool.title) pour ce type de fichier")
            }
        }
    }

    /// Garde le fichier compressé seulement s'il est plus léger.
    private static func savings(_ source: URL, _ output: URL) throws -> ([URL], String?) {
        let before = Paths.size(source), after = Paths.size(output)
        guard after > 0, after < before else {
            try? FileManager.default.removeItem(at: output)
            throw RondError.failed("Déjà optimisé : aucun gain possible")
        }
        let percent = Int((Double(before - after) / Double(before) * 100).rounded())
        return ([output], "−\(percent) % (\(Paths.human(before)) → \(Paths.human(after)))")
    }

    private static func extractText(_ url: URL) async throws -> String {
        switch FileKind.of(url) {
        case .image: return try await background { try ImageConverter.ocr(url) }
        case .pdf: return try await PDFConverter.text(url)
        case .document: return try DocumentConverter.read(url).string
        default: throw RondError.unsupported(url.lastPathComponent)
        }
    }

    static func copy(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
