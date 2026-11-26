import AppKit
import SwiftUI

struct EditorView: View {
    @ObservedObject var model: EditorModel
    private let accent = Color(red: 1, green: 0.42, blue: 0.16)

    var body: some View {
        VStack(spacing: 0) {
            Picker("Mode", selection: $model.mode) {
                ForEach(model.availableModes) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)

            toolbar
                .frame(height: 46)
                .padding(.horizontal, 16)

            HStack(spacing: 0) {
                EditorCanvas(model: model)
                if model.mode == .adjust {
                    Divider()
                    adjustPanel
                }
            }

            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 560)
    }

    // MARK: Barres d'outils

    @ViewBuilder
    private var toolbar: some View {
        switch model.mode {
        case .crop: cropToolbar
        case .annotate: annotateToolbar
        case .redact: redactToolbar
        case .adjust: adjustToolbar
        }
    }

    private var cropToolbar: some View {
        HStack(spacing: 14) {
            Picker("Format", selection: Binding(get: { model.cropRatio }, set: { model.applyRatio($0) })) {
                ForEach(CropRatio.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            let rect = model.cropRect ?? model.fullRect
            Text("\(Int(rect.width.rounded())) × \(Int(rect.height.rounded())) \(model.isPDF ? "pt" : "px")")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Button("Réinitialiser") { model.resetCrop() }
                .disabled(model.state.crop == nil)
            undoButton
        }
    }

    private var annotateToolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(ShapeKind.allCases) { kind in
                    Button {
                        model.tool = kind
                        // Le surligneur passe au jaune s'il était resté sur la couleur par défaut.
                        if kind == .highlighter && model.color == RGBA.palette[0] { model.color = RGBA.palette[2] }
                    } label: {
                        Image(systemName: kind.symbol)
                            .frame(width: 30, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(model.tool == kind ? accent.opacity(0.22) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(kind.title)
                }
            }
            Divider().frame(height: 22)
            HStack(spacing: 6) {
                ForEach(RGBA.palette, id: \.self) { color in
                    Button { model.color = color } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
                            .overlay(Circle().strokeBorder(accent, lineWidth: 2).padding(-3)
                                .opacity(model.color == color ? 1 : 0))
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider().frame(height: 22)
            Picker("Épaisseur", selection: $model.weight) {
                ForEach(StrokeWeight.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Button("Tout effacer") { model.clearShapes() }
                .disabled((model.state.shapes[model.page] ?? []).isEmpty)
            undoButton
        }
    }

    private var redactToolbar: some View {
        HStack(spacing: 14) {
            Picker("Style", selection: $model.redactStyle) {
                ForEach(RedactStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button { model.detectSensitive() } label: {
                Label("Détecter les infos sensibles", systemImage: "wand.and.stars")
            }
            .help("E-mails, téléphones, adresses, IBAN, cartes bancaires, n° de sécurité sociale")
            Text(model.status ?? "Glisse sur l'image pour masquer une zone")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Tout effacer") { model.clearRedactions() }
                .disabled((model.state.redactions[model.page] ?? []).isEmpty)
            undoButton
        }
    }

    private var adjustToolbar: some View {
        HStack(spacing: 14) {
            Toggle(isOn: binding(\.auto)) { Label("Auto", systemImage: "wand.and.stars") }
                .toggleStyle(.button)
            Toggle(isOn: binding(\.mono)) { Label("Noir et blanc", systemImage: "circle.lefthalf.filled") }
                .toggleStyle(.button)
            Text("Maintiens le clic sur l'image pour comparer avec l'original")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Réinitialiser") { model.resetAdjustments() }
                .disabled(model.state.adjust.isNeutral)
            undoButton
        }
    }

    private var adjustPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            slider("Exposition", \.exposure, -1.5...1.5, neutral: 0)
            slider("Contraste", \.contrast, 0.5...1.5, neutral: 1)
            slider("Saturation", \.saturation, 0...2, neutral: 1)
            slider("Chaleur", \.warmth, -1...1, neutral: 0)
            slider("Netteté", \.sharpness, 0...1, neutral: 0)
            Spacer()
        }
        .padding(18)
        .frame(width: 230)
    }

    private func slider(_ title: String, _ keyPath: WritableKeyPath<Adjustments, Double>,
                        _ range: ClosedRange<Double>, neutral: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                let value = model.state.adjust[keyPath: keyPath] - neutral
                Text(value == 0 ? "0" : String(format: "%+.0f", value / (range.upperBound - neutral) * 100))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: binding(keyPath), in: range) { editing in
                if editing { model.checkpoint() }
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<Adjustments, Value>) -> Binding<Value> {
        Binding(get: { model.state.adjust[keyPath: keyPath] },
                set: { model.state.adjust[keyPath: keyPath] = $0 })
    }

    private var undoButton: some View {
        Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!model.canUndo)
            .help("Annuler (⌘Z)")
    }

    // MARK: Pied de fenêtre

    private var footer: some View {
        HStack(spacing: 12) {
            if model.pageCount > 1 {
                Button { model.page -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(model.page == 0)
                Text("Page \(model.page + 1) / \(model.pageCount)").monospacedDigit()
                Button { model.page += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(model.page >= model.pageCount - 1)
            }
            if model.isPDF && model.state.hasRedactions {
                Label("Les pages caviardées deviendront des images", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            Spacer()
            Button("Fermer") { model.onClose?() }
            Button { model.save() } label: {
                Text(model.saving ? "Enregistrement…" : "Enregistrer une copie")
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!model.state.hasChanges || model.saving)
        }
        .padding(12)
    }
}

/// Demande confirmation avant de fermer un éditeur qui a des modifications non enregistrées.
@MainActor
final class EditorWindowDelegate: NSObject, NSWindowDelegate {
    weak var model: EditorModel?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, model.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Fermer sans enregistrer ?"
        alert.informativeText = "Les modifications de « \(model.url.lastPathComponent) » seront perdues. L'original n'est jamais modifié."
        alert.addButton(withTitle: "Continuer l'édition")
        alert.addButton(withTitle: "Fermer sans enregistrer")
        alert.buttons[1].hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@MainActor
enum Editor {
    private static var windows: [NSWindow] = []
    private static var delegates: [EditorWindowDelegate] = []

    static func open(_ url: URL, mode: EditorMode) {
        do {
            let model = try EditorModel(url: url, mode: mode)
            let controller = NSHostingController(rootView: EditorView(model: model))
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = url.lastPathComponent
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 1040, height: 760))
            window.center()
            let delegate = EditorWindowDelegate()
            delegate.model = model
            window.delegate = delegate
            model.onClose = { [weak window] in window?.performClose(nil) }
            windows.append(window)
            delegates.append(delegate)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
                let closed = note.object as? NSWindow
                MainActor.assumeIsolated {
                    windows.removeAll { $0 === closed }
                    delegates.removeAll { $0.model == nil || closed?.delegate === $0 }
                }
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } catch {
            Toast.failure(error.localizedDescription)
        }
    }

    /// Pour les tests : la fenêtre hors écran, rendue en PNG.
    static func snapshot(_ url: URL, mode: EditorMode, state: EditState, to out: URL) throws {
        let model = try EditorModel(url: url, mode: mode)
        model.state = state
        let host = NSHostingView(rootView: EditorView(model: model).environment(\.colorScheme, .light))
        host.frame = NSRect(x: 0, y: 0, width: 1040, height: 720)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw RondError.failed("Capture impossible") }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw RondError.failed("PNG impossible") }
        try data.write(to: out)
    }
}
