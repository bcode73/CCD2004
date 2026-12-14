import AVFoundation
import SwiftUI
import UIKit
import MetalKit
import CoreImage

enum FlashSetting: String, CaseIterable {
    case auto
    case on
    case off

    var label: String {
        switch self {
        case .auto: "AUTO"
        case .on: "ON"
        case .off: "OFF"
        }
    }

    var symbol: String {
        switch self {
        case .auto: "bolt.badge.automatic.fill"
        case .on: "bolt.fill"
        case .off: "bolt.slash.fill"
        }
    }

    var next: FlashSetting {
        switch self {
        case .auto: .on
        case .on: .off
        case .off: .auto
        }
    }

    var avMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: .auto
        case .on: .on
        case .off: .off
        }
    }
}

enum ZoomLevel: CGFloat, CaseIterable, Identifiable {
    case half = 0.5
    case one = 1
    case two = 2

    var id: CGFloat { rawValue }

    var label: String {
        switch self {
        case .half: ".5x"
        case .one: "1x"
        case .two: "2x"
        }
    }
}

enum CameraError: LocalizedError {
    case unavailable
    case noImageData
    case busy

    var errorDescription: String? {
        switch self {
        case .unavailable: "The camera isn't available right now."
        case .noImageData: "The camera returned an empty photo. Please try again."
        case .busy: "Hold on, still developing the last shot."
        }
    }
}

/// Owns the AVCaptureSession. All session work happens on a private serial queue;
/// published state is always updated on the main thread.
final class CameraManager: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case running
        case denied
        case unavailable
        case simulator
    }

    @Published private(set) var status: Status = .idle
    @Published var flash: FlashSetting = .auto
    @Published private(set) var zoom: ZoomLevel = .one
    @Published private(set) var supportsUltraWide = false
    @Published private(set) var hasFlash = false
    @Published private(set) var isCapturing = false
    @Published private(set) var position: CameraPosition = .back

    let session = AVCaptureSession()
    /// Draws the live, preset-filtered viewfinder (see `LiveFilterView`).
    let liveRenderer = LiveFrameRenderer()

    private let sessionQueue = DispatchQueue(label: "com.ccd2004.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.ccd2004.camera.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    private var isConfigured = false
    /// Device zoom factor that corresponds to the "1x" wide lens on virtual multi-camera devices.
    private var wideZoomFactor: CGFloat = 1
    private var inFlightCaptures: [Int64: PhotoCaptureProcessor] = [:]

    /// Tracks how the phone is held so photos shot in landscape are saved in landscape.
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    #if DEBUG
    private var demoFeedTimer: DispatchSourceTimer?
    #endif

    private let optionsLock = NSLock()
    private var liveOptionsStorage: RenderOptions?

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Front camera has no LED, so flash ON/AUTO becomes a white "screen flash" handled by the UI.
    var usesScreenFlash: Bool {
        position == .front && flash != .off
    }

    /// Preset applied to every viewfinder frame. Pass nil for an unfiltered feed.
    func setLiveOptions(_ options: RenderOptions?) {
        optionsLock.lock()
        liveOptionsStorage = options
        optionsLock.unlock()
    }

    private var liveOptions: RenderOptions? {
        optionsLock.lock()
        defer { optionsLock.unlock() }
        return liveOptionsStorage
    }

    // MARK: Lifecycle

    func start() {
        if Self.isSimulator {
            #if DEBUG
            if startDemoFeedIfRequested() {
                publish { $0.status = .running }
                return
            }
            #endif
            publish { $0.status = .simulator }
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.startSession()
                } else {
                    self.publish { $0.status = .denied }
                }
            }
        default:
            publish { $0.status = .denied }
        }
    }

    func stop() {
        #if DEBUG
        videoQueue.async { [weak self] in
            self?.demoFeedTimer?.cancel()
            self?.demoFeedTimer = nil
        }
        #endif
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.liveRenderer.clear()
            self.publish { manager in
                if manager.status == .running { manager.status = .idle }
            }
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            guard self.device != nil else {
                self.publish { $0.status = .unavailable }
                return
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            self.publish { $0.status = running ? .running : .unavailable }
        }
    }

    private func configureIfNeeded() {
        guard !isConfigured else { return }
        isConfigured = true

        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let camera = Self.camera(for: .back),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        currentInput = input

        guard session.canAddOutput(photoOutput) else {
            session.removeInput(input)
            session.commitConfiguration()
            return
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        configureConnections(mirrored: false)
        session.commitConfiguration()

        adopt(camera, position: .back)
    }

    private func configureConnections(mirrored: Bool) {
        let connections = [photoOutput.connection(with: .video), videoOutput.connection(with: .video)].compactMap { $0 }
        for connection in connections {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirrored
            }
        }
    }

    /// Records the active device and publishes what it can do.
    private func adopt(_ camera: AVCaptureDevice, position: CameraPosition) {
        device = camera
        let ultraWide = camera.deviceType == .builtInTripleCamera || camera.deviceType == .builtInDualWideCamera
        if ultraWide, let switchOver = camera.virtualDeviceSwitchOverVideoZoomFactors.first {
            wideZoomFactor = CGFloat(switchOver.doubleValue)
        } else {
            wideZoomFactor = 1
        }
        applyZoom(.one, on: camera)
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        let flashAvailable = camera.hasFlash
        publish {
            $0.position = position
            $0.supportsUltraWide = ultraWide
            $0.hasFlash = flashAvailable
        }
    }

    private static func camera(for position: CameraPosition) -> AVCaptureDevice? {
        let priority: [AVCaptureDevice.DeviceType]
        switch position {
        case .back:
            priority = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        case .front:
            priority = [.builtInWideAngleCamera, .builtInTrueDepthCamera]
        }
        let avPosition: AVCaptureDevice.Position = position == .back ? .back : .front
        for type in priority {
            if let device = AVCaptureDevice.default(type, for: .video, position: avPosition) {
                return device
            }
        }
        return nil
    }

    // MARK: Controls

    func cycleFlash() {
        flash = flash.next
    }

    /// Flips between the back camera and the selfie camera.
    func switchCamera() {
        if Self.isSimulator {
            position = position == .back ? .front : .back
            zoom = .one
            return
        }
        let target: CameraPosition = position == .back ? .front : .back
        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured,
                  let camera = Self.camera(for: target),
                  let newInput = try? AVCaptureDeviceInput(device: camera) else { return }
            self.liveRenderer.clear()
            self.session.beginConfiguration()
            if let old = self.currentInput {
                self.session.removeInput(old)
            }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.currentInput = newInput
            } else if let old = self.currentInput, self.session.canAddInput(old) {
                self.session.addInput(old)
                self.session.commitConfiguration()
                return
            }
            self.configureConnections(mirrored: target == .front)
            self.session.commitConfiguration()
            self.adopt(camera, position: target)
        }
    }

    func setZoom(_ level: ZoomLevel) {
        if Self.isSimulator {
            zoom = level
            return
        }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            self.applyZoom(level, on: device)
        }
    }

    private func applyZoom(_ level: ZoomLevel, on device: AVCaptureDevice) {
        let target = level.rawValue * wideZoomFactor
        let upper = min(device.maxAvailableVideoZoomFactor, 16)
        let clamped = min(max(target, device.minAvailableVideoZoomFactor), upper)
        do {
            try device.lockForConfiguration()
            device.ramp(toVideoZoomFactor: clamped, withRate: 12)
            device.unlockForConfiguration()
        } catch {
            return
        }
        let applied: ZoomLevel = (level == .half && !supportsUltraWideDevice(device)) ? .one : level
        publish { $0.zoom = applied }
    }

    private func supportsUltraWideDevice(_ device: AVCaptureDevice) -> Bool {
        device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera
    }

    // MARK: Capture

    /// Captures a photo and returns encoded image data (HEIC/JPEG with orientation metadata).
    /// The completion handler is always called on the main thread.
    func capturePhoto(completion: @escaping (Result<Data, Error>) -> Void) {
        if Self.isSimulator {
            Sounds.shutter()
            if let data = Self.makeSimulatorTestShot() {
                completion(.success(data))
            } else {
                completion(.failure(CameraError.unavailable))
            }
            return
        }
        guard status == .running else {
            completion(.failure(CameraError.unavailable))
            return
        }
        guard !isCapturing else {
            completion(.failure(CameraError.busy))
            return
        }
        isCapturing = true
        let flashMode = flash.avMode
        let isFront = position == .front

        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            if !isFront && self.photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            settings.photoQualityPrioritization = .balanced
            self.configureConnections(mirrored: isFront)
            if let angle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture,
               let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }

            let id = settings.uniqueID
            let processor = PhotoCaptureProcessor { [weak self] result in
                guard let self else { return }
                self.sessionQueue.async {
                    self.inFlightCaptures[id] = nil
                }
                DispatchQueue.main.async {
                    self.isCapturing = false
                    completion(result)
                }
            }
            self.inFlightCaptures[id] = processor
            self.photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }

    private func publish(_ update: @escaping (CameraManager) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            update(self)
        }
    }

    // MARK: Simulator fallback

    /// Generates a colourful test scene so the full filter pipeline can be exercised in the Simulator.
    static func makeSimulatorTestShot() -> Data? {
        let size = CGSize(width: 1944, height: 2592)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            let colors = [
                UIColor(red: 0.30, green: 0.55, blue: 0.95, alpha: 1).cgColor,
                UIColor(red: 0.98, green: 0.78, blue: 0.55, alpha: 1).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height * 0.65), options: [])
            }
            UIColor(red: 1, green: 0.95, blue: 0.8, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 1250, y: 420, width: 380, height: 380))

            UIColor(red: 0.16, green: 0.35, blue: 0.22, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: size.height * 0.65, width: size.width, height: size.height * 0.35))

            let bars: [UIColor] = [.white, .yellow, .cyan, .green, .magenta, .red, .blue]
            let barWidth = size.width / CGFloat(bars.count)
            for (index, color) in bars.enumerated() {
                color.setFill()
                cg.fill(CGRect(x: CGFloat(index) * barWidth, y: size.height * 0.72, width: barWidth, height: 260))
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 120, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph
            ]
            ("CCD2004\nSIMULATOR" as NSString).draw(
                in: CGRect(x: 0, y: size.height * 0.33, width: size.width, height: 400),
                withAttributes: attributes
            )
        }
        return image.jpegData(compressionQuality: 0.95)
    }
}

// MARK: - Live filtered frames

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        deliverLiveFrame(CIImage(cvPixelBuffer: pixelBuffer))
    }

    /// Runs one viewfinder frame through the live preset and hands it to the Metal view.
    fileprivate func deliverLiveFrame(_ frame: CIImage) {
        var image = frame
        // Filter at viewfinder resolution so the full CCD chain runs in real time.
        let longest = max(image.extent.width, image.extent.height)
        let target: CGFloat = 720
        if longest > target {
            let scale = target / longest
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        if var options = liveOptions {
            options.grainOffset = CGPoint(x: CGFloat(Int.random(in: 0..<997)), y: CGFloat(Int.random(in: 0..<997)))
            image = CCDFilterEngine.shared.process(image, options: options)
        }
        liveRenderer.enqueue(image)
    }
}

#if DEBUG
extension CameraManager {
    /// Simulator-only: with `-CCDDemoLiveFeed YES`, Documents/demo.jpg is fed through the
    /// live pipeline at 15 fps so the filtered viewfinder can be screenshotted.
    fileprivate func startDemoFeedIfRequested() -> Bool {
        guard UserDefaults.standard.bool(forKey: "CCDDemoLiveFeed") else { return false }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let data = try? Data(contentsOf: documents.appendingPathComponent("demo.jpg")),
              let cgImage = CCDFilterEngine.decode(data: data, maxPixelSize: 1280) else { return false }
        let frame = CIImage(cgImage: cgImage)
        videoQueue.async { [weak self] in
            guard let self, self.demoFeedTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.videoQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(66))
            timer.setEventHandler { [weak self] in
                self?.deliverLiveFrame(frame)
            }
            self.demoFeedTimer = timer
            timer.resume()
        }
        return true
    }
}
#endif

enum CameraPosition: Equatable {
    case back
    case front
}

// MARK: - Metal viewfinder

/// Receives filtered frames from the capture queue and draws the newest one into an MTKView.
final class LiveFrameRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?
    private let colorSpace: CGColorSpace
    private let lock = NSLock()
    private var latest: CIImage?
    private var hasNewFrame = false

    override init() {
        let metalDevice = MTLCreateSystemDefaultDevice()
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        device = metalDevice
        commandQueue = metalDevice?.makeCommandQueue()
        colorSpace = space
        if let metalDevice {
            context = CIContext(mtlDevice: metalDevice, options: [
                .workingColorSpace: space,
                .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
                .cacheIntermediates: false
            ])
        } else {
            context = nil
        }
        super.init()
    }

    var isAvailable: Bool { context != nil }

    func enqueue(_ image: CIImage) {
        lock.lock()
        latest = image
        hasNewFrame = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        latest = nil
        hasNewFrame = true
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let image = latest
        let isNew = hasNewFrame
        hasNewFrame = false
        lock.unlock()

        guard isNew,
              let context,
              let commandQueue,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        let size = view.drawableSize
        let bounds = CGRect(origin: .zero, size: size)
        var frame = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: bounds)
        if let image, image.extent.width > 0, image.extent.height > 0 {
            // Aspect-fill the drawable, centred.
            let scale = max(size.width / image.extent.width, size.height / image.extent.height)
            var scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (size.width - scaled.extent.width) / 2 - scaled.extent.minX
            let dy = (size.height - scaled.extent.height) / 2 - scaled.extent.minY
            scaled = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
            frame = scaled.cropped(to: bounds).composited(over: frame)
        }
        context.render(frame, to: drawable.texture, commandBuffer: commandBuffer, bounds: bounds, colorSpace: colorSpace)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// SwiftUI wrapper for the live CCD viewfinder.
struct LiveFilterView: UIViewRepresentable {
    let renderer: LiveFrameRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.autoResizeDrawable = true
        view.backgroundColor = .black
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.delegate = renderer
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}

// MARK: - Capture delegate

private final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (Result<Data, Error>) -> Void

    init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            completion(.failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            completion(.failure(CameraError.noImageData))
            return
        }
        completion(.success(data))
    }
}

// MARK: - Plain preview (fallback when Metal is unavailable)

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass guarantees this cast.
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }
}
