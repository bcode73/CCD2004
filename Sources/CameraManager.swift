import AVFoundation
import SwiftUI
import UIKit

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

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.ccd2004.camera.session", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var isConfigured = false
    /// Device zoom factor that corresponds to the "1x" wide lens on virtual multi-camera devices.
    private var wideZoomFactor: CGFloat = 1
    private var inFlightCaptures: [Int64: PhotoCaptureProcessor] = [:]

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    // MARK: Lifecycle

    func start() {
        if Self.isSimulator {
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
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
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

        guard let camera = Self.bestBackCamera(),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        guard session.canAddOutput(photoOutput) else {
            session.removeInput(input)
            session.commitConfiguration()
            return
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        session.commitConfiguration()

        device = camera
        let ultraWide = camera.deviceType == .builtInTripleCamera || camera.deviceType == .builtInDualWideCamera
        if ultraWide, let switchOver = camera.virtualDeviceSwitchOverVideoZoomFactors.first {
            wideZoomFactor = CGFloat(switchOver.doubleValue)
        } else {
            wideZoomFactor = 1
        }
        applyZoom(.one, on: camera)

        let flashAvailable = camera.hasFlash
        publish {
            $0.supportsUltraWide = ultraWide
            $0.hasFlash = flashAvailable
        }
    }

    private static func bestBackCamera() -> AVCaptureDevice? {
        let priority: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera
        ]
        for type in priority {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }

    // MARK: Controls

    func cycleFlash() {
        flash = flash.next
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

        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            settings.photoQualityPrioritization = .balanced
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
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

// MARK: - Live preview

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
