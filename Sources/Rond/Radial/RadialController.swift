import AppKit

/// Détecte « un fichier est en train d'être glissé avec Shift » dans n'importe quelle app.
@MainActor
final class DragWatcher {
    var onShiftDrag: (([URL], NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private var monitors: [Any] = []
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var changeCountAtMouseDown = 0
    private var mouseIsDown = false
    private var fileURLs: [URL]?
    private var fired = false
    private var pollTimer: Timer?

    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(monitor)
        }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        endGesture()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            beginGesture()
        case .leftMouseDragged:
            if !mouseIsDown { beginGesture() }
            if fileURLs == nil, dragPasteboard.changeCount != changeCountAtMouseDown {
                let urls = readFileURLs()
                fileURLs = urls
                if !urls.isEmpty { startPolling() }
            }
            checkShift()
        case .leftMouseUp:
            endGesture()
        default:
            break
        }
    }

    private func beginGesture() {
        mouseIsDown = true
        changeCountAtMouseDown = dragPasteboard.changeCount
        fileURLs = nil
        fired = false
    }

    private func readFileURLs() -> [URL] {
        (dragPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func checkShift() {
        guard !fired, let urls = fileURLs, !urls.isEmpty, NSEvent.modifierFlags.contains(.shift) else { return }
        fired = true
        onShiftDrag?(urls, NSEvent.mouseLocation)
    }

    /// Pendant un glisser de fichier : Shift peut être pressé sans bouger la souris.
    private func startPolling() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 { self.endGesture() } else { self.checkShift() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func endGesture() {
        pollTimer?.invalidate()
        pollTimer = nil
        let wasFired = fired
        mouseIsDown = false
        fileURLs = nil
        fired = false
        if wasFired { onDragEnded?() }
    }
}

final class RadialPanel: NSPanel {
    let radialView: RadialView
    private let backdrop: NSView
    private var presentation = 0

    init() {
        let size = RadialView.size(for: .empty)
        radialView = RadialView(frame: NSRect(origin: .zero, size: size))
        backdrop = Self.makeBackdrop(frame: NSRect(origin: .zero, size: size))
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(backdrop)
        container.addSubview(radialView)
        contentView = container
    }

    /// Un ou deux anneaux : la fenêtre et le fond en verre s'adaptent.
    private func layout(for model: RingModel) {
        let size = RadialView.size(for: model)
        setContentSize(size)
        contentView?.frame = NSRect(origin: .zero, size: size)
        radialView.frame = NSRect(origin: .zero, size: size)
        let side = (RadialView.outerRadius(for: model) + 8) * 2
        backdrop.frame = NSRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView {
            glass.cornerRadius = side / 2
        } else {
            backdrop.layer?.cornerRadius = side / 2
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static func makeBackdrop(frame: NSRect) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = frame.width / 2
            return glass
        }
        let effect = NSVisualEffectView(frame: frame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = frame.width / 2
        effect.layer?.masksToBounds = true
        return effect
    }

    func present(_ model: RingModel, at point: NSPoint) {
        presentation += 1
        layout(for: model)
        radialView.model = model
        let size = frame.size
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        if let bounds = screen?.frame {
            origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
            origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        }
        setFrameOrigin(origin)
        alphaValue = 0
        orderFrontRegardless()
        radialView.animateIn()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            self.animator().alphaValue = 1
        }
    }

    func dismiss() {
        guard isVisible else { return }
        let current = presentation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.presentation == current else { return }
                self.orderOut(nil)
            }
        })
    }
}

/// Relie la détection du glisser, le cercle et l'exécution des actions.
@MainActor
final class RadialController {
    var enabled = false {
        didSet { enabled ? watcher.start() : watcher.stop() }
    }

    private let watcher = DragWatcher()
    private lazy var panel = RadialPanel()
    private var generation = 0

    init() {
        watcher.onShiftDrag = { [weak self] urls, point in self?.show(urls: urls, at: point) }
        watcher.onDragEnded = { [weak self] in self?.dragEnded() }
    }

    func show(urls: [URL], at point: NSPoint) {
        let model = RingCatalog.model(for: urls)
        guard !model.isEmpty else { return }
        generation += 1
        panel.radialView.onDrop = { [weak self] item, dropped in
            self?.hide()
            ActionRunner.run(item.action, urls: dropped)
        }
        panel.present(model, at: point)
    }

    private func dragEnded() {
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.generation == current else { return }
            self.hide()
        }
    }

    func hide() {
        panel.dismiss()
    }
}
