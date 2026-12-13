import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers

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
    @Published var showingOriginal = false
    @Published var toast: String?
    @Published var errorMessage: String?
    @Published var pickerItem: PhotosPickerItem? {
        didSet {
            if let item = pickerItem {
                load(item)
            }
        }
    }

    @Published private(set) var originalPreview: UIImage?
    @Published private(set) var processedPreview: UIImage?
    @Published private(set) var hasPhoto = false
    @Published private(set) var isProcessing = false
    @Published private(set) var isLoadingPhoto = false

    /// Free tier renders the "CCD2004" corner mark; set by the view from StoreManager.isPro.
    var watermark = true {
        didSet { if oldValue != watermark { refreshPreview() } }
    }

    private var sourceImage: CGImage?
    private var previewSource: CGImage?
    private var sessionID = UUID()
    private var renderTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let engine = CCDFilterEngine.shared

    /// Identifies "this photo with this look", so re-exporting the same result never costs a second free export.
    var exportToken: String {
        "\(sessionID.uuidString)|\(preset.rawValue)|\(dateMode.rawValue)"
    }

    var renderOptions: RenderOptions {
        RenderOptions(preset: preset, dateStamp: dateMode, watermark: watermark, date: Date())
    }

    var displayedImage: UIImage? {
        if showingOriginal {
            return originalPreview
        }
        return processedPreview ?? originalPreview
    }

    // MARK: Loading

    private func load(_ item: PhotosPickerItem) {
        isLoadingPhoto = true
        Task {
            if let data = await Self.loadImageData(from: item) {
                await ingest(data: data)
            } else {
                errorMessage = "That photo couldn't be loaded. If it's stored in iCloud, open it in Photos once so it downloads, then try again."
            }
            isLoadingPhoto = false
            pickerItem = nil
        }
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
    func ingest(data: Data) async {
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
        sessionID = UUID()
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
    }

    // MARK: Rendering

    func refreshPreview() {
        guard let previewSource else { return }
        renderTask?.cancel()
        let source = SendableBox(previewSource)
        let options = renderOptions
        let engine = self.engine
        isProcessing = true
        renderTask = Task {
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
}

// MARK: - Main screen

@MainActor
struct CameraStudioView: View {
    @EnvironmentObject private var store: StoreManager
    @StateObject private var vm = StudioViewModel()
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var paywallReason: PaywallReason?
    @State private var showPicker = false
    @State private var shutterBlink = false
    @State private var isSaving = false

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
                controlDeck
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 6)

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
            selection: $vm.pickerItem,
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
            syncCamera()
        }
        .onChange(of: store.isPro) { _, isPro in
            vm.watermark = !isPro
        }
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
    /// `-CCDDemoPro YES`, `-CCDDemoExport YES`. A photo at Documents/demo.jpg is used if present.
    private func applyDemoLaunchArguments() async {
        let defaults = UserDefaults.standard
        guard let screen = defaults.string(forKey: "CCDDemoScreen") else { return }
        if defaults.bool(forKey: "CCDDemoPro") {
            store.demoUnlock()
        }
        if let raw = defaults.string(forKey: "CCDDemoPreset"), let preset = CCDPreset(rawValue: raw) {
            vm.preset = preset
        }
        switch screen {
        case "live":
            vm.mode = .live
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
        case "paywall":
            paywallReason = .lockedPreset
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
            if vm.isLoadingPhoto {
                developingOverlay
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
            CameraPreviewView(session: camera.session)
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
                    .foregroundStyle(Theme.lcdAmber)
                    .shadow(color: .black, radius: 2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.45)))
                    .allowsHitTesting(false)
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
            } else if vm.mode == .live && (camera.status == .running || camera.status == .simulator) {
                liveControls
            }
        }
        .padding(10)
    }

    private var hudTitle: String {
        if vm.hasPhoto {
            if vm.showingOriginal { return "PLAYBACK · ORIGINAL" }
            return vm.isProcessing ? "PROCESSING…" : "PLAYBACK · \(vm.preset.displayName)"
        }
        switch vm.mode {
        case .importPhoto: return "MEMORY STICK · READY"
        case .live: return "● \(vm.preset.displayName) · ISO AUTO"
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
            .disabled(!camera.hasFlash && !CameraManager.isSimulator)
            .accessibilityLabel("Flash \(camera.flash.label)")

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
                    .disabled(level == .half && !camera.supportsUltraWide && !CameraManager.isSimulator)
                    .accessibilityLabel("Zoom \(level.label)")
                }
            }
        }
    }

    private var developingOverlay: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 10) {
                ProgressView()
                    .tint(Theme.lcdGreen)
                Text("DEVELOPING…")
                    .font(Theme.lcd(18))
                    .foregroundStyle(Theme.lcdGreen)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Presets

    private var presetStrip: some View {
        HStack(spacing: 8) {
            ForEach(CCDPreset.allCases) { preset in
                PresetCard(
                    preset: preset,
                    isSelected: vm.preset == preset,
                    isLocked: preset.isPro && !store.isPro
                ) {
                    select(preset)
                }
            }
        }
    }

    // MARK: Control deck

    private var controlDeck: some View {
        HStack(alignment: .center, spacing: 12) {
            dateButton
                .frame(width: 96)
            Spacer(minLength: 0)
            shutterButton
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                saveButton
                shareButton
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
            .frame(height: 76)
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
        .disabled(camera.isCapturing || vm.isLoadingPhoto)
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
        .disabled(!vm.hasPhoto || isSaving)
    }

    @ViewBuilder
    private var shareButton: some View {
        let token = vm.exportToken
        if vm.hasPhoto && store.canExport(token: token) {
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
                    Haptics.error()
                    paywallReason = .exportLimit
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
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brushedSilver))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.silverLight.opacity(0.7), lineWidth: 1))
    }

    // MARK: Actions

    private func switchMode(to mode: StudioViewModel.Mode) {
        guard mode != vm.mode else { return }
        vm.clearPhoto()
        vm.mode = mode
    }

    private func select(_ preset: CCDPreset) {
        if preset.isPro && !store.isPro {
            paywallReason = .lockedPreset
            return
        }
        vm.preset = preset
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
        guard camera.status == .running || camera.status == .simulator else {
            vm.errorMessage = "The camera isn't ready yet."
            return
        }
        Haptics.shutter()
        shutterBlink = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            withAnimation(.easeOut(duration: 0.25)) {
                shutterBlink = false
            }
        }
        camera.capturePhoto { result in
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
        guard store.canExport(token: token) else {
            Haptics.error()
            paywallReason = .exportLimit
            return
        }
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
            } catch {
                Haptics.error()
                vm.errorMessage = error.localizedDescription
            }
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
