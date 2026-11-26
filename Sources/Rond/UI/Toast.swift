import AppKit
import SwiftUI

/// NSHostingView qui accepte le premier clic même quand Rond n'est pas l'app active.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class ToastModel: ObservableObject {
    @Published var text = ""
    @Published var symbol: String?
    @Published var tint: Color = .green
    @Published var busy = false
    @Published var hint: String?
}

struct ToastView: View {
    @ObservedObject var model: ToastModel
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if model.busy {
                ProgressView().controlSize(.small)
            } else if let symbol = model.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.tint)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.text)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let hint = model.hint {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Capsule(style: .continuous).fill(Color(white: 0.09).opacity(0.92)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

/// Petite bulle en bas de l'écran : progression, résultat (cliquable), erreur.
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static let model = ToastModel()
    private static var outputs: [URL] = []
    private static var hideWork: DispatchWorkItem?
    private static var generation = 0
    private static let size = NSSize(width: 620, height: 70)

    static func progress(_ text: String) {
        outputs = []
        show(text: text, symbol: nil, tint: .white, busy: true, hint: nil, duration: nil)
    }

    static func success(_ text: String, outputs: [URL] = []) {
        self.outputs = outputs
        show(text: text, symbol: "checkmark.circle.fill", tint: .green, busy: false,
             hint: outputs.isEmpty ? nil : "Cliquer pour afficher dans le Finder", duration: outputs.isEmpty ? 2.2 : 4)
    }

    static func failure(_ text: String) {
        outputs = []
        show(text: text, symbol: "exclamationmark.triangle.fill", tint: .orange, busy: false, hint: nil, duration: 5)
    }

    private static func show(text: String, symbol: String?, tint: Color, busy: Bool, hint: String?, duration: TimeInterval?) {
        model.text = text
        model.symbol = symbol
        model.tint = tint
        model.busy = busy
        model.hint = hint

        let panel = self.panel ?? makePanel()
        self.panel = panel
        generation += 1
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 36))
        }
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
        hideWork?.cancel()
        if let duration {
            let work = DispatchWorkItem { MainActor.assumeIsolated { hide() } }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    static func hide() {
        guard let panel, panel.isVisible else { return }
        let current = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if generation == current { panel.orderOut(nil) }
            }
        })
    }

    private static func reveal() {
        guard !outputs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
        hide()
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = FirstMouseHostingView(rootView: ToastView(model: model, onTap: { Toast.reveal() }))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        return panel
    }
}
