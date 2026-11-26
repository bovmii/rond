import AppKit
import PDFKit

@MainActor
final class EditorModel: ObservableObject {
    let url: URL
    let isPDF: Bool
    let pageCount: Int
    private let pdf: PDFDocument?
    private let fullImage: CGImage?

    @Published var mode: EditorMode
    @Published var page = 0 { didSet { if page != oldValue { loadPage() } } }
    @Published var state = EditState() {
        didSet { if state.adjust != oldValue.adjust { updatePreview() } }
    }
    @Published private(set) var basePreview: CGImage?
    @Published private(set) var preview: CGImage?
    @Published private(set) var pageSize: CGSize = .zero

    @Published var tool: ShapeKind = .pen
    @Published var color: RGBA = RGBA.palette[0]
    @Published var weight: StrokeWeight = .medium
    @Published var redactStyle: RedactStyle = .black
    @Published var cropRatio: CropRatio = .free
    @Published var comparing = false
    @Published var status: String?
    @Published var saving = false
    @Published private(set) var canUndo = false

    private var history: [EditState] = [] { didSet { canUndo = !history.isEmpty } }
    var onClose: (() -> Void)?
    private(set) var didSave = false
    var hasUnsavedChanges: Bool { state.hasChanges && !didSave }

    var availableModes: [EditorMode] { isPDF ? [.crop, .annotate, .redact] : EditorMode.allCases }

    init(url: URL, mode: EditorMode) throws {
        self.url = url
        if FileKind.of(url) == .pdf {
            let document = try PDFConverter.open(url)
            guard document.pageCount > 0 else { throw RondError.failed("Ce PDF ne contient aucune page") }
            pdf = document
            pageCount = document.pageCount
            fullImage = nil
            isPDF = true
        } else {
            fullImage = try ImageKit.load(url).image
            pdf = nil
            pageCount = 1
            isPDF = false
        }
        self.mode = (isPDF && mode == .adjust) ? .crop : mode
        loadPage()
    }

    // MARK: Aperçu

    private func loadPage() {
        if let pdf, let page = pdf.page(at: page) {
            let size = PDFConverter.displaySize(page)
            pageSize = size
            basePreview = PDFConverter.render(page, dpi: min(220, 2000 / max(size.width, size.height, 1) * 72))
        } else if let fullImage {
            pageSize = CGSize(width: fullImage.width, height: fullImage.height)
            let longest = CGFloat(max(fullImage.width, fullImage.height))
            basePreview = longest > 2000 ? ((try? ImageKit.scaled(fullImage, factor: 2000 / longest)) ?? fullImage) : fullImage
        }
        updatePreview()
    }

    private func updatePreview() {
        guard let basePreview else { preview = nil; return }
        preview = state.adjust.isNeutral ? basePreview : (Adjuster.apply(state.adjust, to: basePreview) ?? basePreview)
    }

    // MARK: Historique

    func checkpoint() {
        history.append(state)
        if history.count > 200 { history.removeFirst() }
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        state = previous
    }

    // MARK: Annotations et caviardage

    func addShape(_ shape: Shape) {
        checkpoint()
        state.shapes[page, default: []].append(shape)
    }

    func addRedaction(_ rect: CGRect) {
        checkpoint()
        state.redactions[page, default: []].append(Redaction(rect: rect, style: redactStyle))
    }

    func clearShapes() {
        guard !(state.shapes[page] ?? []).isEmpty else { return }
        checkpoint()
        state.shapes[page] = []
    }

    func clearRedactions() {
        guard !(state.redactions[page] ?? []).isEmpty else { return }
        checkpoint()
        state.redactions[page] = []
        status = nil
    }

    func detectSensitive() {
        guard let image = basePreview else { return }
        status = "Recherche…"
        let size = pageSize
        Task { @MainActor in
            do {
                let boxes = try await background { try SensitiveDetector.detect(in: image) }
                guard !boxes.isEmpty else {
                    status = "Rien de sensible trouvé sur cette page"
                    return
                }
                checkpoint()
                for box in boxes {
                    let rect = CGRect(x: box.minX * size.width, y: box.minY * size.height,
                                      width: box.width * size.width, height: box.height * size.height)
                    let padding = rect.height * 0.15
                    state.redactions[page, default: []].append(
                        Redaction(rect: rect.insetBy(dx: -padding, dy: -padding), style: redactStyle))
                }
                status = boxes.count == 1 ? "1 élément masqué" : "\(boxes.count) éléments masqués"
            } catch {
                status = "Détection impossible"
            }
        }
    }

    // MARK: Recadrage

    var fullRect: CGRect { CGRect(origin: .zero, size: pageSize) }
    var cropRect: CGRect? { state.crop == nil ? nil : state.cropRect(in: pageSize) }

    /// Pendant un glisser : pas d'entrée d'historique à chaque mouvement.
    func setCropLive(_ rect: CGRect?) {
        guard let rect, pageSize.width > 0, pageSize.height > 0 else { state.crop = nil; return }
        state.crop = CGRect(x: rect.minX / pageSize.width, y: rect.minY / pageSize.height,
                            width: rect.width / pageSize.width, height: rect.height / pageSize.height)
    }

    func resetCrop() {
        guard state.crop != nil else { return }
        checkpoint()
        state.crop = nil
        cropRatio = .free
    }

    func applyRatio(_ ratio: CropRatio) {
        cropRatio = ratio
        guard let value = ratio.value(for: pageSize) else { return }
        let current = cropRect ?? fullRect
        var width = current.width, height = current.height
        if width / height > value { width = height * value } else { height = width / value }
        checkpoint()
        setCropLive(CGRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height))
    }

    // MARK: Retouche

    func resetAdjustments() {
        guard !state.adjust.isNeutral else { return }
        checkpoint()
        state.adjust = Adjustments()
    }

    // MARK: Enregistrement

    func save() {
        guard state.hasChanges, !saving else { return }
        saving = true
        let state = self.state, url = self.url, isPDF = self.isPDF
        Task { @MainActor in
            do {
                let out = try await background {
                    isPDF ? try EditorExport.exportPDF(url: url, state: state)
                          : try EditorExport.exportImage(url: url, state: state)
                }
                Toast.success("\(out.lastPathComponent) créé", outputs: [out])
                didSave = true
                onClose?()
            } catch {
                saving = false
                Toast.failure(error.localizedDescription)
            }
        }
    }
}
