import AppKit
import SwiftUI

struct SelectionBarView: View {
    let actions: [BarAction]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1, height: 18)
                }
                BarButton(action: action)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.11).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 1))
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}

private struct BarButton: View {
    let action: BarAction
    @State private var hovering = false

    var body: some View {
        Button(action: action.perform) {
            Group {
                switch action.label {
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: 13, weight: .semibold))
                case .text(let string):
                    Text(string).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .frame(minWidth: 30, minHeight: 26)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? Color.white.opacity(0.17) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(action.help)
    }
}

/// La barre flottante elle-même (ne vole jamais le focus à l'app en cours).
@MainActor
final class SelectionBar {
    private var panel: NSPanel?

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(actions: [BarAction], anchor: NSPoint) {
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        let host = FirstMouseHostingView(rootView: SelectionBarView(actions: actions))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: anchor.x - size.width / 2, y: anchor.y + 12)
        if origin.y + size.height > visible.maxY { origin.y = anchor.y - size.height - 30 }
        origin.x = min(max(origin.x, visible.minX + 6), visible.maxX - size.width - 6)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func hideIfFar(from point: NSPoint) {
        guard let panel, panel.isVisible else { return }
        if !panel.frame.insetBy(dx: -240, dy: -170).contains(point) { hide() }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 34),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }
}

/// Surveille les sélections de texte à la souris (glisser, double ou triple clic).
@MainActor
final class SelectionController {
    var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            enabled ? start() : stop()
        }
    }

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var downPoint: NSPoint = .zero
    private var downOnText = false
    private var pending: DispatchWorkItem?
    private let bar = SelectionBar()

    /// À rappeler quand l'autorisation d'accessibilité change.
    func restart() {
        guard enabled else { return }
        stop()
        start()
    }

    private func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown,
                                           .keyDown, .scrollWheel, .mouseMoved]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(monitor)
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.bar.hide() }
        })
    }

    private func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        pending?.cancel()
        bar.hide()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pending?.cancel()
            bar.hide()
            downPoint = NSEvent.mouseLocation
            downOnText = SelectionReader.pointLooksLikeText(downPoint)
        case .leftMouseUp:
            let up = NSEvent.mouseLocation
            let dragged = hypot(up.x - downPoint.x, up.y - downPoint.y) > 6
            guard dragged || event.clickCount >= 2 else { return }
            let anchor = NSPoint(x: dragged ? (up.x + downPoint.x) / 2 : up.x, y: max(up.y, downPoint.y))
            let allowCopy = downOnText
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.evaluate(anchor: anchor, allowCopy: allowCopy) }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        case .mouseMoved:
            bar.hideIfFar(from: NSEvent.mouseLocation)
        default:
            pending?.cancel()
            bar.hide()
        }
    }

    private func evaluate(anchor: NSPoint, allowCopy: Bool) {
        guard enabled, AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }

        if let context = SelectionReader.readViaAccessibility() {
            show(context, anchor: anchor)
        } else if allowCopy, NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            SelectionReader.readViaCopy { [weak self] text in
                guard let self, let text else { return }
                self.show(SelectionContext(text: text, editable: false, element: nil), anchor: anchor)
            }
        }
    }

    private func show(_ context: SelectionContext, anchor: NSPoint) {
        let trimmed = context.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 50_000 else { return }
        let actions = TextActions.build(for: context, dismiss: { [weak self] in self?.bar.hide() })
        bar.show(actions: actions, anchor: anchor)
    }
}
