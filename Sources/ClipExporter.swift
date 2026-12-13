import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation

enum ClipError: LocalizedError {
    case writerFailed
    case noFrames

    var errorDescription: String? {
        switch self {
        case .writerFailed: "Couldn't create the video clip. Please try again."
        case .noFrames: "There's no photo to turn into a clip yet."
        }
    }
}

/// Builds a 6-second vertical (1080x1920) before/after clip:
/// original photo -> shutter flash -> CCD shot, with a slow push-in and LCD labels.
enum ClipExporter {
    static let canvas = CGSize(width: 1080, height: 1920)
    static let fps: Int32 = 30
    static let duration: Double = 6
    static let flashTime: Double = 2.0
    static let flashLength: Double = 0.35

    static func export(
        original: CGImage,
        processed: CGImage,
        presetName: String,
        caption: String?
    ) async throws -> URL {
        let engine = CCDFilterEngine.shared
        let scene = ClipScene(original: original, processed: processed, presetName: presetName, caption: caption, engine: engine)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CCD2004-clip-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(canvas.width),
            AVVideoHeightKey: Int(canvas.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 10_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(canvas.width),
                kCVPixelBufferHeightKey as String: Int(canvas.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
        )
        guard writer.canAdd(input) else { throw ClipError.writerFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ClipError.writerFailed }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = Int(duration * Double(fps))
        for index in 0..<totalFrames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? ClipError.writerFailed }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw ClipError.writerFailed }
            engine.render(scene.frame(at: Double(index) / Double(fps)), to: buffer)
            let time = CMTime(value: CMTimeValue(index), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? ClipError.writerFailed
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ClipError.writerFailed }
        return url
    }
}

/// Pre-built layers for each clip frame; only cheap transforms happen per frame.
private struct ClipScene {
    let bounds: CGRect
    let originalForeground: CIImage
    let processedForeground: CIImage
    let originalBackground: CIImage
    let processedBackground: CIImage
    let beforeLabel: CIImage?
    let afterLabel: CIImage?
    let caption: CIImage?

    init(original: CGImage, processed: CGImage, presetName: String, caption captionText: String?, engine: CCDFilterEngine) {
        bounds = CGRect(origin: .zero, size: ClipExporter.canvas)
        originalForeground = CIImage(cgImage: original)
        processedForeground = CIImage(cgImage: processed)
        originalBackground = Self.blurredBackdrop(CIImage(cgImage: original), bounds: bounds, engine: engine)
        processedBackground = Self.blurredBackdrop(CIImage(cgImage: processed), bounds: bounds, engine: engine)

        let amber = CGColor(srgbRed: 1, green: 0.7, blue: 0.22, alpha: 1)
        let amberGlow = CGColor(srgbRed: 1, green: 0.45, blue: 0.05, alpha: 0.9)
        let green = CGColor(srgbRed: 0.61, green: 1, blue: 0.34, alpha: 1)
        let greenGlow = CGColor(srgbRed: 0.35, green: 1, blue: 0.2, alpha: 0.8)
        beforeLabel = CCDFilterEngine.makeGlowText(
            "PLAYBACK · ORIGINAL", fontNames: ["Menlo-Bold", "Courier-Bold"], size: 42,
            color: amber, glow: amberGlow, glowRadius: 10
        ).map { CIImage(cgImage: $0) }
        afterLabel = CCDFilterEngine.makeGlowText(
            "● CCD2004 · \(presetName)", fontNames: ["Menlo-Bold", "Courier-Bold"], size: 42,
            color: green, glow: greenGlow, glowRadius: 10
        ).map { CIImage(cgImage: $0) }
        caption = captionText.flatMap {
            CCDFilterEngine.makeGlowText(
                $0, fontNames: ["Menlo-Bold", "Courier-Bold"], size: 34,
                color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85),
                glow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6), glowRadius: 6
            )
        }.map { CIImage(cgImage: $0) }
    }

    /// Blurred, darkened aspect-fill copy of the photo, rendered once.
    private static func blurredBackdrop(_ image: CIImage, bounds: CGRect, engine: CCDFilterEngine) -> CIImage {
        let scale = max(bounds.width / image.extent.width, bounds.height / image.extent.height)
        var fill = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        fill = fill.transformed(by: CGAffineTransform(
            translationX: (bounds.width - fill.extent.width) / 2 - fill.extent.minX,
            y: (bounds.height - fill.extent.height) / 2 - fill.extent.minY
        ))
        let blurred = fill.clampedToExtent().applyingGaussianBlur(sigma: 45).cropped(to: bounds)
        let dim = CIFilter.colorControls()
        dim.inputImage = blurred
        dim.brightness = -0.28
        dim.saturation = 1.1
        let result = (dim.outputImage ?? blurred).cropped(to: bounds)
        if let rendered = engine.makeCGImage(result) {
            return CIImage(cgImage: rendered)
        }
        return result
    }

    func frame(at time: Double) -> CIImage {
        let isAfter = time >= ClipExporter.flashTime
        let local = isAfter
            ? (time - ClipExporter.flashTime) / (ClipExporter.duration - ClipExporter.flashTime)
            : time / ClipExporter.flashTime
        let background = isAfter ? processedBackground : originalBackground
        let photo = isAfter ? processedForeground : originalForeground

        // Fit the photo into the canvas with room for labels, plus a slow push-in.
        let maxWidth = bounds.width - 120
        let maxHeight = bounds.height - 560
        let fit = min(maxWidth / photo.extent.width, maxHeight / photo.extent.height)
        let zoom = fit * (1 + 0.04 * CGFloat(local))
        var placed = photo.transformed(by: CGAffineTransform(scaleX: zoom, y: zoom))
        placed = placed.transformed(by: CGAffineTransform(
            translationX: (bounds.width - placed.extent.width) / 2 - placed.extent.minX,
            y: (bounds.height - placed.extent.height) / 2 - placed.extent.minY + 20
        ))

        var frame = placed.composited(over: background)

        if let label = isAfter ? afterLabel : beforeLabel {
            let positioned = label.transformed(by: CGAffineTransform(
                translationX: (bounds.width - label.extent.width) / 2,
                y: bounds.height - 230
            ))
            frame = positioned.composited(over: frame)
        }
        if let caption {
            let positioned = caption.transformed(by: CGAffineTransform(
                translationX: (bounds.width - caption.extent.width) / 2,
                y: 150
            ))
            frame = positioned.composited(over: frame)
        }

        // Shutter: a hard white flash that decays into the CCD shot.
        let sinceFlash = time - ClipExporter.flashTime
        if sinceFlash >= 0 && sinceFlash < ClipExporter.flashLength {
            let alpha = sinceFlash < 0.05 ? 1.0 : max(0, 1 - (sinceFlash - 0.05) / (ClipExporter.flashLength - 0.05))
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(alpha))).cropped(to: bounds)
            frame = white.composited(over: frame)
        } else if time > ClipExporter.flashTime - 0.12 && time < ClipExporter.flashTime {
            // Brief black "shutter close" right before the flash.
            frame = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: bounds)
        }
        return frame.cropped(to: bounds)
    }
}
