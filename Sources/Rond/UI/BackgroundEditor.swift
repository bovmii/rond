import AppKit
import SwiftUI

struct Backdrop: Identifiable {
    let id: Int
    let name: String
    let colors: [NSColor]
}

enum Backdrops {
    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(displayP3Red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let all: [Backdrop] = {
        let gradients: [(String, [UInt32])] = [
            ("Mandarine", [0xFFB347, 0xFF6B3D, 0xE8447A]),
            ("Coucher de soleil", [0xFFD86F, 0xFC6262]),
            ("Pêche", [0xFFE0C7, 0xFFB6A3]),
            ("Lavande", [0xE0C3FC, 0x8EC5FC]),
            ("Holo", [0xFBC2EB, 0xA6C1EE, 0xC2E9FB]),
            ("Menthe", [0xD4FC79, 0x96E6A1]),
            ("Aurore", [0x43E97B, 0x38F9D7, 0x6A82FB]),
            ("Océan", [0x2E3192, 0x1BFFFF]),
            ("Rose", [0xFF9A9E, 0xFAD0C4]),
            ("Nuit", [0x0F2027, 0x203A43, 0x2C5364]),
        ]
        let solids: [(String, UInt32)] = [
            ("Blanc", 0xFFFFFF), ("Gris clair", 0xF2F2F5), ("Jaune", 0xFFD60A), ("Vert", 0x34C759),
            ("Turquoise", 0x30B0C7), ("Bleu", 0x0A84FF), ("Indigo", 0x5E5CE6), ("Framboise", 0xFF375F),
            ("Graphite", 0x1C1C1E), ("Noir", 0x000000),
        ]
        var result: [Backdrop] = []
        for (name, colors) in gradients { result.append(Backdrop(id: result.count, name: name, colors: colors.map(hex))) }
        for (name, color) in solids { result.append(Backdrop(id: result.count, name: name, colors: [hex(color)])) }
        return result
    }()
}

enum AspectRatio: String, CaseIterable, Identifiable {
    case auto = "Auto", square = "1:1", wide = "16:9", portrait = "4:5"
    var id: String { rawValue }
    var value: CGFloat? {
        switch self {
        case .auto: return nil
        case .square: return 1
        case .wide: return 16 / 9
        case .portrait: return 4 / 5
        }
    }
}

/// Réglages exprimés en fraction du plus grand côté : l'aperçu et l'export donnent le même résultat.
struct BGStyle: Equatable {
    var backdrop = 0
    var padding: Double = 0.10
    var corner: Double = 0.035
    var shadow: Double = 0.03
    var ratio: AspectRatio = .auto
}

enum BGRenderer {
    static func render(_ image: CGImage, style: BGStyle, maxSide: CGFloat? = nil) -> CGImage? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let longest = max(width, height)
        let padding = CGFloat(style.padding) * longest
        let corner = min(CGFloat(style.corner) * longest, min(width, height) / 2)
        let shadow = CGFloat(style.shadow) * longest
        var canvasWidth = width + 2 * padding, canvasHeight = height + 2 * padding
        if let ratio = style.ratio.value {
            if canvasWidth / canvasHeight < ratio { canvasWidth = canvasHeight * ratio } else { canvasHeight = canvasWidth / ratio }
        }
        let scale = maxSide.map { min(1, $0 / max(canvasWidth, canvasHeight)) } ?? 1
        let pixelWidth = max(1, Int((canvasWidth * scale).rounded()))
        let pixelHeight = max(1, Int((canvasHeight * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)

        let canvas = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        let backdrop = Backdrops.all[min(max(style.backdrop, 0), Backdrops.all.count - 1)]
        if backdrop.colors.count == 1 {
            context.setFillColor(backdrop.colors[0].cgColor)
            context.fill(canvas)
        } else if let gradient = CGGradient(colorsSpace: space, colors: backdrop.colors.map(\.cgColor) as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: CGPoint(x: canvas.minX, y: canvas.maxY),
                                       end: CGPoint(x: canvas.maxX, y: canvas.minY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        let rect = CGRect(x: (canvasWidth - width) / 2, y: (canvasHeight - height) / 2, width: width, height: height)
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        context.saveGState()
        if shadow > 0 {
            // L'ombre n'est pas affectée par la mise à l'échelle : on l'applique nous-mêmes.
            context.setShadow(offset: CGSize(width: 0, height: -shadow * 0.35 * scale), blur: shadow * scale,
                              color: CGColor(gray: 0, alpha: 0.45))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.addPath(path)
        context.clip()
        context.draw(image, in: rect)
        context.endTransparencyLayer()
        context.restoreGState()
        return context.makeImage()
    }
}

@MainActor
final class BGEditorModel: ObservableObject {
    let url: URL
    let full: CGImage
    private let previewSource: CGImage
    @Published var style = BGStyle() { didSet { refresh() } }
    @Published private(set) var preview: NSImage?
    @Published var saving = false
    var onClose: (() -> Void)?

    init(url: URL) throws {
        self.url = url
        if FileKind.of(url) == .pdf {
            guard let page = try PDFConverter.open(url).page(at: 0), let image = PDFConverter.render(page, dpi: 200) else {
                throw RondError.unreadable(url.lastPathComponent)
            }
            full = image
        } else {
            full = try ImageKit.load(url).image
        }
        let longest = CGFloat(max(full.width, full.height))
        previewSource = longest > 900 ? ((try? ImageKit.scaled(full, factor: 900 / longest)) ?? full) : full
        refresh()
    }

    func pixels(_ fraction: Double) -> Int { Int((fraction * Double(max(full.width, full.height))).rounded()) }

    func refresh() {
        guard let image = BGRenderer.render(previewSource, style: style, maxSide: 1000) else { return }
        preview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func reset() { style = BGStyle() }

    func save() {
        saving = true
        let image = full, style = self.style, source = url
        Task { @MainActor in
            do {
                let out = try await background { () throws -> URL in
                    guard let rendered = BGRenderer.render(image, style: style) else { throw RondError.failed("Rendu impossible") }
                    let out = Paths.output(for: source, ext: "png", tag: "fond")
                    try ImageKit.write(rendered, to: out, type: .png)
                    return out
                }
                Toast.success("\(out.lastPathComponent) créé", outputs: [out])
                onClose?()
            } catch {
                saving = false
                Toast.failure(error.localizedDescription)
            }
        }
    }
}

struct BackgroundEditorView: View {
    @ObservedObject var model: BGEditorModel
    private let accent = Color(red: 1, green: 0.42, blue: 0.16)

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05))
                if let preview = model.preview {
                    Image(nsImage: preview)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(14)
                }
            }
            .frame(height: 340)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    label("Fond")
                    VStack(alignment: .leading, spacing: 8) {
                        swatchRow(Array(Backdrops.all.prefix(10)))
                        swatchRow(Array(Backdrops.all.dropFirst(10)))
                    }
                }
                GridRow { label("Marge"); slider($model.style.padding, 0...0.4) }
                GridRow { label("Coins"); slider($model.style.corner, 0...0.15) }
                GridRow { label("Ombre"); slider($model.style.shadow, 0...0.08) }
                GridRow {
                    label("Format")
                    Picker("Format", selection: $model.style.ratio) {
                        ForEach(AspectRatio.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            Divider()

            HStack {
                Button("Réinitialiser") { model.reset() }
                Spacer()
                Button { model.save() } label: {
                    Text(model.saving ? "Enregistrement…" : "Enregistrer avec le fond")
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.saving)
            }
        }
        .padding(20)
        .padding(.top, 6)
        .frame(width: 540)
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
    }

    private func slider(_ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Slider(value: value, in: range)
            Text("\(model.pixels(value.wrappedValue)) px")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
    }

    private func swatchRow(_ backdrops: [Backdrop]) -> some View {
        HStack(spacing: 7) {
            ForEach(backdrops) { backdrop in
                Button { model.style.backdrop = backdrop.id } label: {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(fill(for: backdrop))
                        .frame(width: 24, height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(accent, lineWidth: 2)
                            .padding(-3)
                            .opacity(model.style.backdrop == backdrop.id ? 1 : 0))
                }
                .buttonStyle(.plain)
                .help(backdrop.name)
            }
        }
    }

    private func fill(for backdrop: Backdrop) -> AnyShapeStyle {
        if backdrop.colors.count == 1 { return AnyShapeStyle(Color(nsColor: backdrop.colors[0])) }
        return AnyShapeStyle(LinearGradient(colors: backdrop.colors.map { Color(nsColor: $0) },
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

@MainActor
enum BackgroundEditor {
    private static var windows: [NSWindow] = []

    static func open(_ url: URL) {
        do {
            let model = try BGEditorModel(url: url)
            let controller = NSHostingController(rootView: BackgroundEditorView(model: model))
            controller.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.title = "Ajouter un fond — \(url.lastPathComponent)"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            model.onClose = { [weak window] in window?.close() }
            windows.append(window)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
                let closed = note.object as? NSWindow
                MainActor.assumeIsolated { windows.removeAll { $0 === closed } }
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } catch {
            Toast.failure(error.localizedDescription)
        }
    }
}
