import AppKit
import SwiftUI

/// Mode ligne de commande, pour tester sans interface :
///   Rond --convert <fichier> <format>
///   Rond --tool <outil> <fichier>…
///   Rond --ring <fichier>
///   Rond --snapshot-radial <sortie.png> <fichier> [in:N|out:N|hub] [light|dark]
///   Rond --snapshot-bar <sortie.png> <texte> [editable]
///   Rond --snapshot-bg <sortie.png> <image>
///   Rond --icon <sortie.png> [taille]
@MainActor
enum CLI {
    static func run(_ arguments: [String]) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        ActionRunner.usesPasteboard = false
        Task { @MainActor in
            do {
                try await execute(arguments)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Erreur : \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
        exit(0)
    }

    private static func execute(_ args: [String]) async throws {
        func argument(_ index: Int) throws -> String {
            guard index < args.count else { throw RondError.failed("Argument manquant (voir CLI.swift)") }
            return args[index]
        }
        func file(_ index: Int) throws -> URL { URL(fileURLWithPath: try argument(index)).standardizedFileURL }

        switch args.first ?? "" {
        case "--convert":
            guard let format = Format(rawValue: try argument(2)) else { throw RondError.unsupported(try argument(2)) }
            report(try await ActionRunner.perform(.convert(format), [try file(1)]))

        case "--tool":
            guard let tool = Tool(rawValue: try argument(1)) else { throw RondError.unsupported(try argument(1)) }
            let urls = try (2..<max(args.count, 3)).map(file)
            report(try await ActionRunner.perform(.tool(tool), urls))

        case "--ring":
            let model = RingCatalog.model(for: [try file(1)])
            print("Source :", model.sourceLabel, "·", model.kind)
            print("Intérieur :", model.inner.map(\.title).joined(separator: " "))
            print("Extérieur :", model.outer.map(\.title).joined(separator: " "))

        case "--snapshot-radial":
            let out = try file(1)
            let model = RingCatalog.model(for: [try file(2)])
            let view = RadialView(frame: NSRect(origin: .zero, size: RadialView.size(for: model)))
            let dark = args.count > 4 && args[4] == "dark"
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.model = model
            // Survol : « in:2 », « out:5 », « hub » ou rien.
            let hover = args.count > 3 ? args[3] : ""
            if hover == "hub" { view.setZoneForSnapshot(.hub) }
            if hover.hasPrefix("in:"), let i = Int(hover.dropFirst(3)) { view.setZoneForSnapshot(.inner(i)) }
            if hover.hasPrefix("out:"), let i = Int(hover.dropFirst(4)) { view.setZoneForSnapshot(.outer(i)) }
            let size = view.bounds.size
            try renderPNG(size: size, scale: 2, to: out) {
                NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.72, blue: 0.32, alpha: 1),
                                    NSColor(srgbRed: 0.93, green: 0.40, blue: 0.35, alpha: 1),
                                    NSColor(srgbRed: 0.62, green: 0.48, blue: 0.80, alpha: 1)])?
                    .draw(in: NSRect(origin: .zero, size: size), angle: -40)
                let r = RadialView.outerRadius(for: model) + 8
                (dark ? NSColor(white: 0.1, alpha: 0.45) : NSColor(white: 1, alpha: 0.35)).setFill()
                NSBezierPath(ovalIn: NSRect(x: size.width / 2 - r, y: size.height / 2 - r, width: r * 2, height: r * 2)).fill()
                NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                    view.draw(view.bounds)
                }
            }
            print(out.path)

        case "--snapshot-bar":
            let out = try file(1)
            let context = SelectionContext(text: try argument(2), editable: args.count > 3 && args[3] == "editable", element: nil)
            let renderer = ImageRenderer(content: SelectionBarView(actions: TextActions.build(for: context, dismiss: {})).padding(10))
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw RondError.failed("Rendu impossible") }
            try ImageKit.write(image, to: out, type: .png)
            print(out.path)

        case "--snapshot-bg":
            let out = try file(1)
            let model = try BGEditorModel(url: try file(2))
            guard let image = BGRenderer.render(model.full, style: BGStyle(), maxSide: 1200) else { throw RondError.failed("Rendu impossible") }
            try ImageKit.write(image, to: out, type: .png)
            print(out.path)

        case "--edit-test", "--snapshot-editor":
            // --edit-test <fichier>  ·  --snapshot-editor <sortie.png> <fichier> <crop|annotate|redact|adjust>
            let snapshot = args[0] == "--snapshot-editor"
            let url = try file(snapshot ? 2 : 1)
            let state = try sampleState(for: url)
            if snapshot {
                let out = try file(1)
                let mode = EditorMode(rawValue: args.count > 3 ? args[3] : "annotate") ?? .annotate
                try Editor.snapshot(url, mode: mode, state: state, to: out)
                print(out.path)
            } else {
                let isPDF = FileKind.of(url) == .pdf
                let out = try await background {
                    isPDF ? try EditorExport.exportPDF(url: url, state: state) : try EditorExport.exportImage(url: url, state: state)
                }
                print(out.path)
            }

        case "--detect":
            let image = try ImageKit.load(try file(1)).image
            let boxes = try await background { try SensitiveDetector.detect(in: image) }
            print("\(boxes.count) zone(s) sensible(s)")

        case "--icon":
            let out = try file(1)
            let side = CGFloat(Double(args.count > 2 ? args[2] : "1024") ?? 1024)
            try renderPNG(size: NSSize(width: side, height: side), scale: 1, to: out) {
                Art.drawAppIcon(in: NSRect(x: 0, y: 0, width: side, height: side))
            }
            print(out.path)

        default:
            print("Commandes : --convert, --tool, --ring, --snapshot-radial, --snapshot-bar, --snapshot-bg, --icon")
        }
    }

    /// Modifications de démonstration, proportionnelles à la page.
    private static func sampleState(for url: URL) throws -> EditState {
        let size: CGSize
        if FileKind.of(url) == .pdf, let page = try PDFConverter.open(url).page(at: 0) {
            size = PDFConverter.displaySize(page)
        } else {
            let image = try ImageKit.load(url).image
            size = CGSize(width: image.width, height: image.height)
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
        let unit = max(size.width, size.height) / 160
        var state = EditState()
        state.crop = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.85)
        state.shapes[0] = [
            Shape(kind: .arrow, points: [point(0.2, 0.75), point(0.45, 0.6)], color: RGBA.palette[0], width: unit),
            Shape(kind: .rectangle, points: [point(0.5, 0.55), point(0.9, 0.7)], color: RGBA.palette[4], width: unit),
            Shape(kind: .ellipse, points: [point(0.1, 0.2), point(0.35, 0.32)], color: RGBA.palette[3], width: unit),
            Shape(kind: .highlighter, points: [point(0.1, 0.45), point(0.5, 0.45)], color: RGBA.palette[2], width: unit),
            Shape(kind: .pen, points: (0..<30).map { i in point(0.55 + CGFloat(i) * 0.012, 0.3 + sin(CGFloat(i) / 3) * 0.03) },
                  color: RGBA.palette[5], width: unit),
            Shape(kind: .text, points: [point(0.12, 0.88)], color: RGBA.palette[0], width: 0,
                  text: "Annoté avec Rond ✓", fontSize: unit * 5),
        ]
        state.redactions[0] = [
            Redaction(rect: CGRect(origin: point(0.55, 0.78), size: CGSize(width: size.width * 0.3, height: size.height * 0.05)), style: .black),
            Redaction(rect: CGRect(origin: point(0.1, 0.55), size: CGSize(width: size.width * 0.3, height: size.height * 0.1)), style: .pixels),
        ]
        if FileKind.of(url) != .pdf { state.adjust.warmth = 0.4 }
        return state
    }

    private static func report(_ outcome: Outcome) {
        outcome.outputs.forEach { print($0.path) }
        if let text = outcome.text { print("---\n\(text.prefix(400))\n---") }
        outcome.failures.forEach { print("Échec :", $0) }
        print(outcome.summary)
    }

    private static func renderPNG(size: NSSize, scale: CGFloat, to url: URL, draw: () -> Void) throws {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { throw RondError.failed("Rendu impossible") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        transform.concat()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { throw RondError.failed("PNG impossible") }
        try data.write(to: url)
    }
}
