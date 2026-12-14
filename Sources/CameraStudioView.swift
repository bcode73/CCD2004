import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers
import StoreKit

// MARK: - View model

@MainActor
final class StudioViewModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case importPhoto
        case live

        var id: String { rawValue }

        var label: String {
            switch self {
            case .importPhoto: "IMPORT"
            case .live: "LIVE"
            }
        }

        var symbol: String {
            switch self {
            case .importPhoto: "photo.on.rectangle"
            case .live: "camera.viewfinder"
            }
        }
    }

    @Published var mode: Mode = .importPhoto
    @Published var preset: CCDPreset = .cyber04 {
        didSet { if oldValue != preset { refreshPreview() } }
    }
    @Published var dateMode: DateStampMode = .y2004 {
        didSet { if oldValue != dateMode { refreshPreview() } }
    }
    /// Preset strength, 0 = untouched original, 1 = full CCD look.
    @Published var intensity: Double = 1 {
        didSet { if oldValue != intensity { refreshPreview(debounce: true) } }
    }
    @Published var showingOriginal = false
    @Published var toast: String?
    @Published var errorMessage: String?
    @Published var pickerItems: [PhotosPickerItem] = [] {
        didSet {
            if !pickerItems.isEmpty {
                load(pickerItems)
            }
        }
    }

    @Published private(set) var originalPreview: UIImage?
    @Published private(set) var processedPreview: UIImage?
    @Published private(set) var hasPhoto = false
    @Published private(set) var isProcessing = false
    @Published private(set) var isLoadingPhoto = false
    @Published private(set) var loadingLabel: String?
    /// Photos from a multi-select import; empty for a single photo or a camera shot.
    @Published private(set) var batch: [Data] = []
    @Published private(set) var batchIndex = 0

    /// Free tier renders the "CCD2004" corner mark; set by the view from StoreManager.isPro.
    var watermark = true {
        didSet { if oldValue != watermark { refreshPreview() } }
    }

    private var sourceImage: CGImage?
    private var previewSource: CGImage?
    private var sessionID = UUID()
    private var batchIDs: [UUID] = []
    private var renderTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let engine = CCDFilterEngine.shared

    /// Identifies "this photo with this look", so re-exporting the same result never costs a second free export.
    var exportToken: String {
        token(for: sessionID)
    }

    private func token(for id: UUID) -> String {
        "\(id.uuidString)|\(preset.rawValue)|\(dateMode.rawValue)|\(Int((intensity * 100).rounded()))"
    }

    var renderOptions: RenderOptions {
        RenderOptions(preset: preset, dateStamp: dateMode, watermark: watermark, date: Date(), intensity: intensity)
    }

    /// Changes whenever the live viewfinder needs new filter options.
    var liveSignature: String {
        "\(preset.rawValue)|\(dateMode.rawValue)|\(watermark)|\(Int((intensity * 100).rounded()))"
    }

    var isBatch: Bool { batch.count > 1 }

    var batchTokens: [String] { batchIDs.map { token(for: $0) } }

    var displayedImage: UIImage? {
        if showingOriginal {
            return originalPreview
        }
        return processedPreview ?? originalPreview
    }

    // MARK: Loading

    private func load(_ items: [PhotosPickerItem]) {
        isLoadingPhoto = true
        let total = items.count
        loadingLabel = total > 1 ? "LOADING 0/\(total)" : nil
        Task {
            var loaded: [Data] = []
            for (index, item) in items.enumerated() {
                if let data = await Self.loadImageData(from: item) {
                    loaded.append(data)
                }
                if total > 1 {
                    loadingLabel = "LOADING \(index + 1)/\(total)"
                }
            }
            loadingLabel = nil
            isLoadingPhoto = false
            pickerItems = []
            guard !loaded.isEmpty else {
                errorMessage = total > 1
                    ? "Those photos couldn't be loaded. If they're stored in iCloud, open them in Photos once so they download, then try again."
                    : "That photo couldn't be loaded. If it's stored in iCloud, open it in Photos once so it downloads, then try again."
                return
            }
            await open(loaded)
            if loaded.count < total {
                showToast("\(total - loaded.count) PHOTO\(total - loaded.count == 1 ? "" : "S") SKIPPED")
            }
        }
    }

    /// Starts an editing session with one photo, or a batch when several were picked.
    func open(_ photos: [Data]) async {
        guard let first = photos.first else { return }
        let ids = photos.map { _ in UUID() }
        batch = photos.count > 1 ? photos : []
        batchIDs = photos.count > 1 ? ids : []
        batchIndex = 0
        await ingest(data: first, id: ids[0], keepBatch: true)
    }

    /// Moves through a multi-photo import (offset -1 / +1).
    func stepBatch(_ offset: Int) {
        guard isBatch, !isLoadingPhoto else { return }
        let next = batchIndex + offset
        guard batch.indices.contains(next) else { return }
        batchIndex = next
        let data = batch[next]
        let id = batchIDs[next]
        Task { await ingest(data: data, id: id, keepBatch: true) }
    }

    /// Tries several representations, because a single `Data` request fails for some
    /// HEIC / iCloud / edited items with `TransferableSupportError`.
    private static func loadImageData(from item: PhotosPickerItem) async -> Data? {
        if let file = try? await item.loadTransferable(type: PickedImageFile.self) {
            return file.data
        }
        if let data = try? await item.loadTransferable(type: Data.self) {
            return data
        }
        return nil
    }

    /// Decodes captured or imported photo data and starts a new editing session.
    func ingest(data: Data, id: UUID = UUID(), keepBatch: Bool = false) async {
        if !keepBatch {
            batch = []
            batchIDs = []
            batchIndex = 0
        }
        isLoadingPhoto = true
        let engine = self.engine
        let decoded = await Task.detached(priority: .userInitiated) { () -> SendableBox<(CGImage, CGImage)?> in
            guard let full = CCDFilterEngine.decode(data: data, maxPixelSize: CCDFilterEngine.exportMaxPixel) else {
                return SendableBox(nil)
            }
            let preview = engine.downscaled(full, maxPixelSize: CCDFilterEngine.previewMaxPixel) ?? full
            return SendableBox((full, preview))
        }.value
        isLoadingPhoto = false

        guard let images = decoded.value else {
            errorMessage = "This image format isn't supported."
            return
        }
        renderTask?.cancel()
        sourceImage = images.0
        previewSource = images.1
        originalPreview = UIImage(cgImage: images.1)
        processedPreview = nil
        sessionID = id
        showingOriginal = false
        hasPhoto = true
        refreshPreview()
    }

    func clearPhoto() {
        renderTask?.cancel()
        sourceImage = nil
        previewSource = nil
        originalPreview = nil
        processedPreview = nil
        showingOriginal = false
        isProcessing = false
        hasPhoto = false
        batch = []
        batchIDs = []
        batchIndex = 0
    }

    // MARK: Rendering

    func refreshPreview(debounce: Bool = false) {
        guard let previewSource else { return }
        renderTask?.cancel()
        let source = SendableBox(previewSource)
        let options = renderOptions
        let engine = self.engine
        isProcessing = true
        renderTask = Task {
            if debounce {
                // Slider drags fire constantly; only render once the finger settles briefly.
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return }
            }
            let output = await Task.detached(priority: .userInitiated) { () -> SendableBox<CGImage?> in
                SendableBox(engine.renderCGImage(source.value, options: options))
            }.value
            guard !Task.isCancelled else { return }
            if let image = output.value {
                processedPreview = UIImage(cgImage: image)
            }
            isProcessing = false
        }
    }

    /// Full-resolution (5MP class) JPEG of the current edit.
    func renderExportJPEG() async -> Data? {
        guard let sourceImage else { return nil }
        let source = SendableBox(sourceImage)
        let options = renderOptions
        let engine = self.engine
        return await Task.detached(priority: .userInitiated) {
            engine.renderJPEG(source.value, options: options)
        }.value
    }

    /// Freezes the batch and the current look, so changing presets or photos mid-save can't mix looks.
    func makeBatchJob() -> BatchExportJob? {
        guard isBatch else { return nil }
        return BatchExportJob(photos: batch, tokens: batchTokens, options: renderOptions)
    }

    /// 6-second vertical before/after video of the current photo.
    func renderClip() async throws -> URL {
        guard let previewSource else { throw ClipError.noFrames }
        let source = SendableBox(previewSource)
        let options = renderOptions
        let engine = self.engine
        let name = preset.displayName
        let caption: String? = watermark ? "MADE WITH CCD2004" : nil
        return try await Task.detached(priority: .userInitiated) { () async throws -> URL in
            guard let processed = engine.renderCGImage(source.value, options: options) else {
                throw ClipError.writerFailed
            }
            return try await ClipExporter.export(
                original: source.value,
                processed: processed,
                presetName: name,
                caption: caption
            )
        }.value
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}

/// A snapshot of a batch import to be saved with one look.
struct BatchExportJob: Sendable {
    let photos: [Data]
    let tokens: [String]
    let options: RenderOptions

    var count: Int { photos.count }

    /// Full-resolution JPEG of one photo of the batch.
    func renderJPEG(at index: Int) async -> Data? {
        let data = photos[index]
        let options = self.options
        return await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let full = CCDFilterEngine.decode(data: data, maxPixelSize: CCDFilterEngine.exportMaxPixel) else {
                return nil
            }
            return CCDFilterEngine.shared.renderJPEG(full, options: options)
        }.value
    }
}

// MARK: - Import helpers

/// Receives a picked photo as a file (the most reliable path for HEIC and iCloud items),
/// falling back to an in-memory image representation.
struct PickedImageFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            // The received file is temporary, so read it before returning.
            PickedImageFile(data: try Data(contentsOf: received.file))
        }
        DataRepresentation(importedContentType: .image) { data in
            PickedImageFile(data: data)
        }
    }
}

// MARK: - Export helpers

enum ExportError: LocalizedError {
    case renderFailed
    case photoAccessDenied

    var errorDescription: String? {
        switch self {
        case .renderFailed:
            "Couldn't develop this photo. Please try again."
        case .photoAccessDenied:
            "CCD2004 needs permission to add photos. Enable it in Settings › Privacy & Security › Photos."
        }
    }
}

/// Lazily rendered full-resolution JPEG for ShareLink (rendered only when the user actually shares).
struct ExportedPhoto: Transferable, Sendable {
    let render: @Sendable () async -> Data?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { photo in
            guard let data = await photo.render() else {
                throw ExportError.renderFailed
            }
            return data
        }
        .suggestedFileName("CCD2004.jpg")
    }
}

enum PhotoLibrarySaver {
    static func save(jpeg data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.photoAccessDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }

    static func save(videoAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.photoAccessDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: url, options: options)
        }
    }
}

// MARK: - Main screen

@MainActor
struct CameraStudioView: View {
    @EnvironmentObject private var store: StoreManager
    @StateObject private var vm = StudioViewModel()
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview

    @State private var paywallReason: PaywallReason?
    @State private var showPicker = false
    @State private var shutterBlink = false
    @State private var isSaving = false
    @State private var screenFlash = false
    /// Shown over the viewfinder during long jobs (batch saves, clip rendering).
    @State private var busyLabel: String?

    var body: some View {
        ZStack {
            Theme.body.ignoresSafeArea()

            VStack(spacing: 12) {
                topBar
                modeSwitch
                viewfinder
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                presetStrip
                strengthRow
                controlDeck
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 6)

            if screenFlash {
                // Selfie "flash": a full-brightness warm white screen lights the face.
                Color(hex: 0xFFF7EE)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if let toast = vm.toast {
                VStack {
                    Spacer()
                    ToastLabel(text: toast)
                        .padding(.bottom, 190)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: vm.toast)
        .photosPicker(
            isPresented: $showPicker,
            selection: $vm.pickerItems,
            maxSelectionCount: 20,
            selectionBehavior: .ordered,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .sheet(item: $paywallReason) { reason in
            PaywallView(reason: reason)
                .environmentObject(store)
                .presentationDragIndicator(.visible)
        }
        .alert(
            "CCD2004",
            isPresented: Binding(
                get: { vm.errorMessage != nil },
                set: { if !$0 { vm.errorMessage = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) { vm.errorMessage = nil }
            },
            message: {
                Text(vm.errorMessage ?? "")
            }
        )
        .onAppear {
            vm.watermark = !store.isPro
            syncLiveOptions()
            syncCamera()
        }
        .onChange(of: store.isPro) { _, isPro in
            vm.watermark = !isPro
            syncLiveOptions()
        }
        .onChange(of: vm.liveSignature) { _, _ in syncLiveOptions() }
        .onChange(of: vm.mode) { _, _ in syncCamera() }
        .onChange(of: vm.hasPhoto) { _, _ in syncCamera() }
        .onChange(of: scenePhase) { _, _ in syncCamera() }
        #if DEBUG
        .task { await applyDemoLaunchArguments() }
        #endif
    }

    #if DEBUG
    /// Debug-only demo states for automated Simulator screenshots, driven by launch arguments:
    /// `-CCDDemoScreen import|live|edited|compare|paywall`, `-CCDDemoPreset <rawValue>`,
    /// `-CCDDemoPro YES`, `-CCDDemoExport YES`, `-CCDDemoClip YES`, `-CCDDemoIntensity 0.5`. A photo at Documents/demo.jpg is used if present.
    private func applyDemoLaunchArguments() async {
        let defaults = UserDefaults.standard
        guard let screen = defaults.string(forKey: "CCDDemoScreen") else { return }
        if defaults.bool(forKey: "CCDDemoPro") {
            store.demoUnlock()
        }
        if let raw = defaults.string(forKey: "CCDDemoPreset"), let preset = CCDPreset(rawValue: raw) {
            vm.preset = preset
        }
        if defaults.object(forKey: "CCDDemoIntensity") != nil {
            vm.intensity = min(max(defaults.double(forKey: "CCDDemoIntensity"), 0), 1)
        }
        switch screen {
        case "live":
            vm.mode = .live
        case "batch":
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let photos = ["demo.jpg", "demo2.jpg", "demo3.jpg", "demo4.jpg"].compactMap {
                try? Data(contentsOf: documents.appendingPathComponent($0))
            }
            let fallback = photos.first ?? CameraManager.makeSimulatorTestShot()
            guard let fallback else { return }
            // Always show a multi-photo roll, repeating the demo photo if only one exists.
            let roll = photos.count > 1 ? photos : Array(repeating: fallback, count: 12)
            await vm.open(roll)
            if defaults.integer(forKey: "CCDDemoBatchIndex") > 0 {
                vm.stepBatch(defaults.integer(forKey: "CCDDemoBatchIndex"))
            }
        case "edited", "compare":
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let demoURL = documents.appendingPathComponent("demo.jpg")
            guard let data = (try? Data(contentsOf: demoURL)) ?? CameraManager.makeSimulatorTestShot() else { return }
            await vm.ingest(data: data)
            if screen == "compare" {
                vm.showingOriginal = true
            }
            if defaults.bool(forKey: "CCDDemoExport"), let jpeg = await vm.renderExportJPEG() {
                let name = "export-\(vm.preset.rawValue).jpg"
                try? jpeg.write(to: documents.appendingPathComponent(name), options: .atomic)
            }
            if defaults.bool(forKey: "CCDDemoClip"), let clip = try? await vm.renderClip() {
                let target = documents.appendingPathComponent("clip-\(vm.preset.rawValue).mp4")
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.moveItem(at: clip, to: target)
            }
        case "paywall":
            paywallReason = PaywallReason(rawValue: defaults.string(forKey: "CCDDemoPaywall") ?? "") ?? .upgrade
        default:
            break
        }
    }
    #endif

    // MARK: Top bar

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("CCD2004")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .italic()
                    .foregroundStyle(Theme.silverGradient)
                Text("DIGITAL STILL CAMERA · 5.0MP")
                    .font(Theme.mono(8, weight: .semibold))
                    .foregroundStyle(Theme.silver.opacity(0.5))
            }
            Spacer()
            statusLCD
            Button {
                paywallReason = .upgrade
            } label: {
                Text(store.isPro ? "PRO ✓" : "PRO")
                    .font(Theme.mono(12, weight: .black))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Capsule().fill(store.isPro ? Theme.lcdGreen : Theme.stampOrange))
                    .overlay(Capsule().stroke(Theme.silverLight.opacity(0.5), lineWidth: 1))
                    .shadow(color: (store.isPro ? Theme.lcdGreen : Theme.stampOrange).opacity(0.5), radius: 6)
            }
            .buttonStyle(TactileButtonStyle())
            .accessibilityLabel(store.isPro ? "Pro unlocked" : "Upgrade to Pro")
        }
        .padding(.top, 6)
    }

    private var statusLCD: some View {
        HStack(spacing: 6) {
            BatteryGlyph()
            Text(store.isPro ? "∞" : "\(store.remainingFreeExports)")
                .font(Theme.lcd(17))
                .foregroundStyle(Theme.lcdGreen)
                .shadow(color: Theme.lcdGreen.opacity(0.6), radius: 3)
            Text(store.isPro ? "PRO" : "FREE")
                .font(Theme.mono(9, weight: .heavy))
                .foregroundStyle(Theme.lcdGreen.opacity(0.75))
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.lcdBackground))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.panelHighlight, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.isPro ? "Pro, unlimited exports" : "\(store.remainingFreeExports) free exports left")
    }

    // MARK: Mode switch

    private var modeSwitch: some View {
        HStack(spacing: 4) {
            ForEach(StudioViewModel.Mode.allCases) { mode in
                Button {
                    switchMode(to: mode)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: mode.symbol)
                        Text(mode.label)
                    }
                    .font(Theme.mono(12, weight: .heavy))
                    .foregroundStyle(vm.mode == mode ? Theme.body : Theme.silver)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background {
                        if vm.mode == mode {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Theme.brushedSilver)
                                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.97))
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.panelHighlight, lineWidth: 1))
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: vm.mode)
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        ZStack {
            Color.black
            viewfinderContent
            hud
            if let busyLabel {
                developingOverlay(busyLabel)
            } else if vm.isLoadingPhoto {
                developingOverlay(vm.loadingLabel ?? "DEVELOPING…")
            }
            if shutterBlink {
                Color.black
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.black, lineWidth: 2))
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.bezelGradient)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Theme.silverDark.opacity(0.5), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
        )
    }

    @ViewBuilder
    private var viewfinderContent: some View {
        if vm.hasPhoto {
            photoReview
        } else if vm.mode == .live {
            liveFeed
        } else {
            importPrompt
        }
    }

    private var photoReview: some View {
        ZStack {
            if let image = vm.displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        // Hold-to-compare: finger down shows the untouched original, release shows the CCD shot.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !vm.showingOriginal {
                        vm.showingOriginal = true
                        Haptics.light()
                    }
                }
                .onEnded { _ in
                    vm.showingOriginal = false
                }
        )
        .accessibilityLabel("Edited photo. Touch and hold to compare with the original.")
    }

    @ViewBuilder
    private var liveFeed: some View {
        switch camera.status {
        case .running, .idle:
            if camera.liveRenderer.isAvailable {
                // Every viewfinder frame runs through the selected CCD preset.
                LiveFilterView(renderer: camera.liveRenderer)
            } else {
                CameraPreviewView(session: camera.session)
            }
        case .simulator:
            SimulatorViewfinder()
        case .denied:
            VStack(spacing: 12) {
                Image(systemName: "camera.badge.ellipsis")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(Theme.silver)
                Text("CAMERA ACCESS OFF")
                    .font(Theme.lcd(22))
                    .foregroundStyle(Theme.lcdAmber)
                Text("Allow camera access to shoot live,\nor switch to IMPORT.")
                    .font(Theme.mono(11, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.silver.opacity(0.7))
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Text("OPEN SETTINGS")
                        .font(Theme.mono(12, weight: .heavy))
                        .foregroundStyle(Theme.body)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Capsule().fill(Theme.brushedSilver))
                }
                .buttonStyle(TactileButtonStyle())
            }
            .padding()
        case .unavailable:
            VStack(spacing: 10) {
                Text("NO CCD SENSOR")
                    .font(Theme.lcd(24))
                    .foregroundStyle(Theme.lcdAmber)
                Text("This device's camera is unavailable.\nUse IMPORT instead.")
                    .font(Theme.mono(11, weight: .medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.silver.opacity(0.7))
            }
        }
    }

    private var importPrompt: some View {
        Button {
            showPicker = true
        } label: {
            VStack(spacing: 14) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(Theme.silver)
                Text("INSERT PHOTO")
                    .font(Theme.lcd(30))
                    .foregroundStyle(Theme.lcdGreen)
                    .shadow(color: Theme.lcdGreen.opacity(0.6), radius: 6)
                Text("TAP TO IMPORT FROM CAMERA ROLL")
                    .font(Theme.mono(11, weight: .bold))
                    .foregroundStyle(Theme.silver.opacity(0.75))
                Text("No permission needed · 100% on-device")
                    .font(Theme.mono(9, weight: .regular))
                    .foregroundStyle(Theme.silver.opacity(0.4))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RadialGradient(
                    colors: [Theme.lcdBackground, .black],
                    center: .center,
                    startRadius: 10,
                    endRadius: 320
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.98))
    }

    private var hud: some View {
        VStack {
            HStack(alignment: .top) {
                Text(hudTitle)
                    .font(Theme.mono(10, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Theme.lcdAmber)
                    .shadow(color: .black, radius: 2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.45)))
                    .allowsHitTesting(false)
                if isPreviewingPro {
                    Button {
                        paywallReason = .lockedPreset
                    } label: {
                        Text("PRO PREVIEW")
                            .font(Theme.mono(9, weight: .black))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.stampOrange))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .accessibilityLabel("Pro preview. Unlock to save with this camera.")
                }
                Spacer()
                if vm.hasPhoto {
                    Button {
                        vm.clearPhoto()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundStyle(Theme.silverLight)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color.black.opacity(0.6)))
                            .overlay(Circle().stroke(Theme.silver.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .accessibilityLabel("Discard photo")
                } else {
                    Text("5M ▣")
                        .font(Theme.mono(10, weight: .heavy))
                        .foregroundStyle(Theme.lcdGreen)
                        .shadow(color: .black, radius: 2)
                        .allowsHitTesting(false)
                }
            }
            Spacer()
            if vm.hasPhoto {
                Text(vm.showingOriginal ? "◀ ORIGINAL" : "HOLD TO COMPARE")
                    .font(Theme.mono(10, weight: .heavy))
                    .foregroundStyle(vm.showingOriginal ? Theme.lcdAmber : Theme.lcdGreen)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .allowsHitTesting(false)
                if vm.isBatch {
                    batchControls
                        .padding(.top, 6)
                }
            } else if vm.mode == .live && (camera.status == .running || camera.status == .simulator) {
                liveControls
            }
        }
        .padding(10)
    }

    private var batchControls: some View {
        HStack(spacing: 6) {
            hudCircleButton("chevron.left", label: "Previous photo") { vm.stepBatch(-1) }
                .disabled(vm.batchIndex == 0)
            Text("\(vm.batchIndex + 1)/\(vm.batch.count)")
                .font(Theme.lcd(16))
                .foregroundStyle(Theme.lcdGreen)
                .shadow(color: Theme.lcdGreen.opacity(0.6), radius: 3)
                .frame(minWidth: 44)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.6)))
            hudCircleButton("chevron.right", label: "Next photo") { vm.stepBatch(1) }
                .disabled(vm.batchIndex >= vm.batch.count - 1)
            Spacer()
            Button {
                saveAll()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down.on.square")
                    Text("SAVE ALL \(vm.batch.count)")
                }
                .lineLimit(1)
                .fixedSize()
                .font(Theme.mono(11, weight: .heavy))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule().fill(Theme.lcdGreen))
                .overlay(Capsule().stroke(Theme.silverLight.opacity(0.5), lineWidth: 1))
            }
            .buttonStyle(TactileButtonStyle())
            .disabled(busyLabel != nil || vm.isLoadingPhoto)
        }
    }

    private func hudCircleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(Theme.silverLight)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.6)))
                .overlay(Circle().stroke(Theme.silver.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(TactileButtonStyle())
        .accessibilityLabel(label)
    }

    private var hudTitle: String {
        if vm.hasPhoto {
            if vm.showingOriginal { return "PLAYBACK · ORIGINAL" }
            return vm.isProcessing ? "PROCESSING…" : "PLAYBACK · \(vm.preset.displayName)"
        }
        switch vm.mode {
        case .importPhoto: return "MEMORY STICK · READY"
        case .live:
            return camera.position == .front
                ? "● \(vm.preset.displayName) · SELFIE"
                : "● \(vm.preset.displayName) · ISO AUTO"
        }
    }

    private var liveControls: some View {
        HStack {
            Button {
                camera.cycleFlash()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: camera.flash.symbol)
                    Text(camera.flash.label)
                }
                .font(Theme.mono(11, weight: .heavy))
                .foregroundStyle(camera.flash == .off ? Theme.silver : Theme.lcdAmber)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .overlay(Capsule().stroke(Theme.silver.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(TactileButtonStyle())
            // The selfie camera always "has" flash: the screen lights up instead.
            .disabled(!camera.hasFlash && camera.position == .back && !CameraManager.isSimulator)
            .accessibilityLabel("Flash \(camera.flash.label)")

            Spacer()

            hudCircleButton("arrow.triangle.2.circlepath.camera", label: "Switch camera") {
                camera.switchCamera()
            }
            .frame(width: 34, height: 34)

            Spacer()

            HStack(spacing: 6) {
                ForEach(ZoomLevel.allCases) { level in
                    Button {
                        camera.setZoom(level)
                    } label: {
                        Text(level.label)
                            .font(Theme.mono(11, weight: .heavy))
                            .foregroundStyle(camera.zoom == level ? Color.black : Theme.silverLight)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(camera.zoom == level ? Theme.lcdAmber : Color.black.opacity(0.6)))
                            .overlay(Circle().stroke(Theme.silver.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .disabled(level == .half && (camera.position == .front || (!camera.supportsUltraWide && !CameraManager.isSimulator)))
                    .opacity(level == .half && camera.position == .front ? 0.35 : 1)
                    .accessibilityLabel("Zoom \(level.label)")
                }
            }
        }
    }

    private func developingOverlay(_ label: String) -> some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 10) {
                ProgressView()
                    .tint(Theme.lcdGreen)
                Text(label)
                    .font(Theme.lcd(18))
                    .foregroundStyle(Theme.lcdGreen)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Presets

    private var presetStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CCDPreset.allCases) { preset in
                        PresetCard(
                            preset: preset,
                            isSelected: vm.preset == preset,
                            isLocked: preset.isPro && !store.isPro
                        ) {
                            select(preset)
                        }
                        .frame(width: 78)
                        .id(preset)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
            }
            .onChange(of: vm.preset) { _, preset in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(preset, anchor: .center)
                }
            }
        }
    }

    private var strengthRow: some View {
        HStack(spacing: 10) {
            Text("STRENGTH")
                .font(Theme.mono(9, weight: .heavy))
                .foregroundStyle(Theme.silver.opacity(0.7))
            Slider(value: $vm.intensity, in: 0...1, onEditingChanged: { editing in
                if !editing { Haptics.light() }
            })
            .tint(Theme.lcdGreen)
            .controlSize(.small)
            Text("\(Int((vm.intensity * 100).rounded()))%")
                .font(Theme.lcd(15))
                .foregroundStyle(Theme.lcdGreen)
                .shadow(color: Theme.lcdGreen.opacity(0.5), radius: 3)
                .frame(width: 48, alignment: .trailing)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.panelHighlight, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Filter strength")
    }

    // MARK: Control deck

    private var controlDeck: some View {
        HStack(alignment: .center, spacing: 12) {
            dateButton
                .frame(width: 96)
            Spacer(minLength: 0)
            shutterButton
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                saveButton
                shareButton
                clipButton
            }
            .frame(width: 96)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Theme.panel)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(
                            LinearGradient(colors: [Theme.silver.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1
                        )
                )
        )
    }

    private var dateButton: some View {
        Button {
            vm.dateMode = vm.dateMode.next
        } label: {
            VStack(spacing: 4) {
                Text("DATE")
                    .font(Theme.mono(9, weight: .heavy))
                    .foregroundStyle(Theme.silver.opacity(0.7))
                Text(vm.dateMode.text(for: Date()) ?? "OFF")
                    .font(Theme.lcd(16))
                    .foregroundStyle(vm.dateMode == .off ? Theme.silverDark : Theme.stampOrange)
                    .shadow(color: vm.dateMode == .off ? .clear : Theme.stampOrange.opacity(0.85), radius: 4)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 88)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.lcdBackground))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.panelHighlight, lineWidth: 1))
        }
        .buttonStyle(TactileButtonStyle())
        .accessibilityLabel("Date stamp \(vm.dateMode.text(for: Date()) ?? "off")")
    }

    private var shutterButton: some View {
        Button {
            shutterAction()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(Theme.bezelGradient)
                        .frame(width: 86, height: 86)
                        .overlay(Circle().stroke(Theme.silverDark.opacity(0.6), lineWidth: 1))
                    Circle()
                        .fill(Theme.brushedSilver)
                        .frame(width: 70, height: 70)
                        .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Theme.silverLight, Theme.silver, Theme.silverDark],
                                center: .topLeading,
                                startRadius: 2,
                                endRadius: 60
                            )
                        )
                        .frame(width: 54, height: 54)
                        .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
                    if camera.isCapturing || vm.isLoadingPhoto {
                        ProgressView()
                            .tint(Theme.body)
                    } else {
                        Image(systemName: shutterSymbol)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Theme.body.opacity(0.75))
                    }
                }
                Text(shutterLabel)
                    .font(Theme.mono(9, weight: .heavy))
                    .foregroundStyle(Theme.silver.opacity(0.75))
            }
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.9))
        .disabled(camera.isCapturing || vm.isLoadingPhoto || screenFlash || busyLabel != nil)
        .accessibilityLabel(shutterLabel)
    }

    private var shutterLabel: String {
        switch vm.mode {
        case .importPhoto: vm.hasPhoto ? "NEW PHOTO" : "IMPORT"
        case .live: vm.hasPhoto ? "RETAKE" : "SHOOT"
        }
    }

    private var shutterSymbol: String {
        switch vm.mode {
        case .importPhoto: "photo.on.rectangle"
        case .live: vm.hasPhoto ? "arrow.counterclockwise" : "camera.fill"
        }
    }

    private var saveButton: some View {
        Button {
            save()
        } label: {
            deckLabel(isSaving ? "SAVING" : "SAVE", symbol: "square.and.arrow.down")
        }
        .buttonStyle(TactileButtonStyle())
        .disabled(!vm.hasPhoto || isSaving || busyLabel != nil)
    }

    private var clipButton: some View {
        Button {
            makeClip()
        } label: {
            deckLabel("CLIP", symbol: "film")
        }
        .buttonStyle(TactileButtonStyle())
        .disabled(!vm.hasPhoto || busyLabel != nil || isSaving)
        .accessibilityLabel("Save a before and after video clip")
    }

    @ViewBuilder
    private var shareButton: some View {
        let token = vm.exportToken
        if vm.hasPhoto && !isPreviewingPro && store.canExport(token: token) {
            ShareLink(
                item: makeExport(token: token),
                preview: SharePreview(
                    "CCD2004 Photo",
                    image: Image(uiImage: vm.processedPreview ?? vm.originalPreview ?? UIImage())
                )
            ) {
                deckLabel("SHARE", symbol: "square.and.arrow.up")
            }
            .buttonStyle(TactileButtonStyle())
        } else {
            Button {
                if vm.hasPhoto {
                    _ = checkExportAllowed(token: token)
                }
            } label: {
                deckLabel("SHARE", symbol: "square.and.arrow.up")
            }
            .buttonStyle(TactileButtonStyle())
            .disabled(!vm.hasPhoto)
        }
    }

    private func deckLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
            Text(title)
                .font(Theme.mono(11, weight: .heavy))
        }
        .foregroundStyle(Theme.body)
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brushedSilver))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.silverLight.opacity(0.7), lineWidth: 1))
    }

    // MARK: Actions

    private func switchMode(to mode: StudioViewModel.Mode) {
        guard mode != vm.mode else { return }
        vm.clearPhoto()
        vm.mode = mode
    }

    /// Free users can try Pro cameras on their photos and in the live viewfinder;
    /// only saving, sharing and clips ask for Pro.
    private var isPreviewingPro: Bool {
        vm.preset.isPro && !store.isPro
    }

    private func select(_ preset: CCDPreset) {
        guard preset != vm.preset else { return }
        vm.preset = preset
        if preset.isPro && !store.isPro {
            vm.showToast("PRO PREVIEW · TRY IT FREE")
        }
    }

    /// Returns false (and shows the paywall) when the current look or quota can't be exported.
    private func checkExportAllowed(token: String) -> Bool {
        if isPreviewingPro {
            Haptics.error()
            paywallReason = .lockedPreset
            return false
        }
        guard store.canExport(token: token) else {
            Haptics.error()
            paywallReason = .exportLimit
            return false
        }
        return true
    }

    private func syncLiveOptions() {
        camera.setLiveOptions(vm.renderOptions)
    }

    private func syncCamera() {
        if vm.mode == .live && !vm.hasPhoto && scenePhase == .active {
            camera.start()
        } else {
            camera.stop()
        }
    }

    private func shutterAction() {
        switch vm.mode {
        case .importPhoto:
            showPicker = true
        case .live:
            if vm.hasPhoto {
                vm.clearPhoto()
            } else {
                shoot()
            }
        }
    }

    private func shoot() {
        guard !screenFlash else { return }
        guard camera.status == .running || camera.status == .simulator else {
            vm.errorMessage = "The camera isn't ready yet."
            return
        }
        guard camera.usesScreenFlash else {
            fireShutter(onCaptured: nil)
            return
        }
        // Selfie flash: light the screen up, let the exposure settle, then shoot.
        let screen = activeScreen
        let previousBrightness = screen?.brightness
        withAnimation(.easeIn(duration: 0.08)) { screenFlash = true }
        screen?.brightness = 1
        Task {
            try? await Task.sleep(for: .milliseconds(320))
            fireShutter {
                if let previousBrightness { screen?.brightness = previousBrightness }
                withAnimation(.easeOut(duration: 0.3)) { screenFlash = false }
            }
        }
    }

    private var activeScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen
    }

    private func fireShutter(onCaptured: (() -> Void)?) {
        Haptics.shutter()
        shutterBlink = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            withAnimation(.easeOut(duration: 0.25)) {
                shutterBlink = false
            }
        }
        camera.capturePhoto { result in
            onCaptured?()
            switch result {
            case .success(let data):
                Task { await vm.ingest(data: data) }
            case .failure(let error):
                Haptics.error()
                vm.errorMessage = error.localizedDescription
            }
        }
    }

    private func save() {
        let token = vm.exportToken
        guard checkExportAllowed(token: token) else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            guard let data = await vm.renderExportJPEG() else {
                vm.errorMessage = ExportError.renderFailed.localizedDescription
                return
            }
            do {
                try await PhotoLibrarySaver.save(jpeg: data)
                store.registerExport(token: token)
                Sounds.shutter()
                Haptics.success()
                if store.isPro {
                    vm.showToast("SAVED TO CAMERA ROLL ✓")
                } else {
                    vm.showToast("SAVED ✓ · \(store.remainingFreeExports) FREE LEFT")
                }
                askForReviewIfDue()
            } catch {
                Haptics.error()
                vm.errorMessage = error.localizedDescription
            }
        }
    }

    private func saveAll() {
        guard let job = vm.makeBatchJob() else { return }
        if isPreviewingPro {
            Haptics.error()
            paywallReason = .lockedPreset
            return
        }
        guard store.canExport(tokens: job.tokens) else {
            Haptics.error()
            paywallReason = .exportLimit
            return
        }
        let total = job.count
        busyLabel = "SAVING 0/\(total)"
        Task {
            defer { busyLabel = nil }
            var saved = 0
            for index in 0..<total {
                busyLabel = "SAVING \(index + 1)/\(total)"
                guard let data = await job.renderJPEG(at: index) else { continue }
                do {
                    try await PhotoLibrarySaver.save(jpeg: data)
                    store.registerExport(token: job.tokens[index])
                    saved += 1
                } catch {
                    Haptics.error()
                    vm.errorMessage = error.localizedDescription
                    return
                }
            }
            Sounds.shutter()
            Haptics.success()
            vm.showToast(saved == total ? "\(saved) PHOTOS SAVED ✓" : "\(saved)/\(total) SAVED")
            if saved > 0 { askForReviewIfDue() }
        }
    }

    private func makeClip() {
        let token = vm.exportToken
        guard checkExportAllowed(token: token) else { return }
        busyLabel = "RENDERING CLIP…"
        Task {
            defer { busyLabel = nil }
            var clipURL: URL?
            defer {
                // Saved clips are moved into Photos; anything left behind is a failed attempt.
                if let clipURL { try? FileManager.default.removeItem(at: clipURL) }
            }
            do {
                let url = try await vm.renderClip()
                clipURL = url
                try await PhotoLibrarySaver.save(videoAt: url)
                store.registerExport(token: token)
                Sounds.shutter()
                Haptics.success()
                vm.showToast(store.isPro ? "CLIP SAVED ✓" : "CLIP SAVED ✓ · \(store.remainingFreeExports) FREE LEFT")
                askForReviewIfDue()
            } catch {
                Haptics.error()
                vm.errorMessage = error.localizedDescription
            }
        }
    }

    /// Asks for an App Store rating right after a happy moment: the 2nd and 10th successful save,
    /// at most once per app version. iOS itself also caps the prompt at 3 times a year.
    private func askForReviewIfDue() {
        guard ReviewPrompt.registerSuccessfulSave() else { return }
        Task {
            // Let the "SAVED" toast land first.
            try? await Task.sleep(for: .seconds(1.2))
            requestReview()
        }
    }

    private func makeExport(token: String) -> ExportedPhoto {
        let model = self.vm
        let storeManager = self.store
        return ExportedPhoto {
            guard let data = await model.renderExportJPEG() else { return nil }
            await storeManager.registerExport(token: token)
            return data
        }
    }
}

// MARK: - Review prompt

enum ReviewPrompt {
    private static let savesKey = "ccd2004.successfulSaves"
    private static let versionKey = "ccd2004.reviewPromptVersion"
    private static let milestones: Set<Int> = [2, 10, 30]

    /// Counts a successful save; returns true when it's a good moment to ask for a rating.
    static func registerSuccessfulSave(defaults: UserDefaults = .standard) -> Bool {
        let count = defaults.integer(forKey: savesKey) + 1
        defaults.set(count, forKey: savesKey)
        guard milestones.contains(count) else { return false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard defaults.string(forKey: versionKey) != version else { return false }
        defaults.set(version, forKey: versionKey)
        return true
    }
}

// MARK: - Components

private struct PresetCard: View {
    let preset: CCDPreset
    let isSelected: Bool
    let isLocked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: preset.swatchHex.0), Color(hex: preset.swatchHex.1)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    if isLocked {
                        Color.black.opacity(0.35)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        Image(systemName: "lock.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.silverLight)
                            .shadow(color: .black, radius: 2)
                    }
                }
                .frame(height: 36)
                Text(preset.displayName)
                    .font(Theme.mono(8, weight: .heavy))
                    .foregroundStyle(isSelected ? Theme.lcdGreen : Theme.silver)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Theme.panelHighlight : Theme.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? Theme.lcdGreen : Theme.panelHighlight, lineWidth: isSelected ? 1.5 : 1)
            )
            .shadow(color: isSelected ? Theme.lcdGreen.opacity(0.35) : .clear, radius: 6)
        }
        .buttonStyle(TactileButtonStyle())
        .accessibilityLabel("\(preset.displayName)\(isLocked ? ", Pro" : "")")
        .accessibilityHint(preset.tagline)
    }
}

private struct ToastLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.lcd(17))
            .foregroundStyle(Theme.lcdGreen)
            .shadow(color: Theme.lcdGreen.opacity(0.6), radius: 4)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Theme.lcdBackground)
                    .overlay(Capsule().stroke(Theme.lcdGreen.opacity(0.4), lineWidth: 1))
            )
            .shadow(color: .black.opacity(0.6), radius: 10)
    }
}

/// Animated LCD static shown instead of the live feed when running in the iOS Simulator.
private struct SimulatorViewfinder: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x10150E), .black], startPoint: .top, endPoint: .bottom)
            TimelineView(.periodic(from: .now, by: 0.12)) { timeline in
                Canvas { context, size in
                    guard size.width > 4, size.height > 4 else { return }
                    var generator = SeededGenerator(seed: UInt64(timeline.date.timeIntervalSinceReferenceDate * 1000))
                    for _ in 0..<260 {
                        let x = CGFloat.random(in: 0..<size.width, using: &generator)
                        let y = CGFloat.random(in: 0..<size.height, using: &generator)
                        let alpha = Double.random(in: 0.04...0.22, using: &generator)
                        context.fill(
                            Path(CGRect(x: x, y: y, width: 3, height: 3)),
                            with: .color(.white.opacity(alpha))
                        )
                    }
                }
            }
            VStack(spacing: 10) {
                Text("NO CCD SENSOR")
                    .font(Theme.lcd(26))
                    .foregroundStyle(Theme.lcdAmber)
                    .shadow(color: Theme.lcdAmber.opacity(0.6), radius: 5)
                Text("SIMULATOR MODE\nPRESS SHUTTER FOR A TEST SHOT")
                    .font(Theme.mono(10, weight: .bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.silver.opacity(0.7))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Tiny deterministic PRNG (SplitMix64) so the static pattern changes once per frame tick.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
