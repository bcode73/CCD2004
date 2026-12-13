import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Foundation
import CoreVideo

// MARK: - Presets

enum CCDPreset: String, CaseIterable, Identifiable, Sendable {
    case cyber04
    case nightFlash
    case sunsetCCD
    case y2kCyan
    case partyFlash
    case photobooth
    case webcam03

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cyber04: "CYBER '04"
        case .nightFlash: "NIGHT FLASH"
        case .sunsetCCD: "SUNSET CCD"
        case .y2kCyan: "Y2K CYAN"
        case .partyFlash: "PARTY FLASH"
        case .photobooth: "PHOTOBOOTH"
        case .webcam03: "WEBCAM '03"
        }
    }

    var tagline: String {
        switch self {
        case .cyber04: "Warm flash bloom · punchy CCD"
        case .nightFlash: "High-ISO grain · halogen pop"
        case .sunsetCCD: "Golden summer · soft halation"
        case .y2kCyan: "Moody teal music-video tint"
        case .partyFlash: "Harsh direct flash · deep black falloff"
        case .photobooth: "Mall photobooth · soft fluorescent glow"
        case .webcam03: "Low-res webcam · noisy & crunchy"
        }
    }

    var isPro: Bool { self != .cyber04 }

    /// Two-stop swatch used for the preset cards (top, bottom).
    var swatchHex: (UInt32, UInt32) {
        switch self {
        case .cyber04: (0xFFD29A, 0xE0603A)
        case .nightFlash: (0xDDE6FF, 0x1B2240)
        case .sunsetCCD: (0xFFC46B, 0xD9485F)
        case .y2kCyan: (0x7FE7FF, 0x1B4D6B)
        case .partyFlash: (0xFFF1E6, 0x7A1F4F)
        case .photobooth: (0xE9F2E1, 0x5E7F6C)
        case .webcam03: (0xC9D6C3, 0x34433A)
        }
    }

    var recipe: CCDRecipe {
        switch self {
        case .cyber04:
            CCDRecipe(
                whiteBalance: 7200, tint: 6, exposure: 0.12,
                curve: [(0, 0.01), (0.25, 0.2), (0.5, 0.52), (0.75, 0.85), (1, 1)],
                saturation: 1.16, contrast: 1.1,
                red: (1.04, 0.02, 0.0), green: (0.0, 1.0, 0.0), blue: (0.0, 0.02, 0.95),
                bias: (0.0, 0.0, 0.008),
                bloomIntensity: 0.35, bloomRadius: 8,
                halationIntensity: 0.24, halationColor: (1.0, 0.55, 0.28),
                flashPop: 0.18, chromaticAberration: 0.0016, vignette: 0.5,
                grainAmount: 0.14, grainChroma: 0.15, grainSize: 1.2, sharpen: 0.5
            )
        case .nightFlash:
            CCDRecipe(
                whiteBalance: 6000, tint: -4, exposure: 0.22,
                curve: [(0, 0.0), (0.2, 0.1), (0.5, 0.53), (0.8, 0.93), (1, 1)],
                saturation: 0.95, contrast: 1.2,
                red: (1.02, 0.0, 0.0), green: (0.0, 1.0, 0.02), blue: (0.0, 0.04, 1.05),
                bias: (-0.015, 0.0, 0.025),
                bloomIntensity: 0.45, bloomRadius: 10,
                halationIntensity: 0.14, halationColor: (1.0, 0.9, 0.8),
                flashPop: 0.32, chromaticAberration: 0.0022, vignette: 0.8,
                grainAmount: 0.26, grainChroma: 0.3, grainSize: 1.5, sharpen: 0.6
            )
        case .sunsetCCD:
            CCDRecipe(
                whiteBalance: 8200, tint: 10, exposure: 0.08,
                curve: [(0, 0.025), (0.25, 0.23), (0.5, 0.54), (0.75, 0.83), (1, 0.98)],
                saturation: 1.1, contrast: 1.04,
                red: (1.08, 0.04, 0.0), green: (0.02, 1.0, 0.0), blue: (0.0, 0.0, 0.87),
                bias: (0.015, 0.008, 0.0),
                bloomIntensity: 0.4, bloomRadius: 14,
                halationIntensity: 0.45, halationColor: (1.0, 0.55, 0.25),
                flashPop: 0.1, chromaticAberration: 0.0014, vignette: 0.55,
                grainAmount: 0.14, grainChroma: 0.12, grainSize: 1.3, sharpen: 0.3
            )
        case .y2kCyan:
            CCDRecipe(
                whiteBalance: 5600, tint: -12, exposure: 0.04,
                curve: [(0, 0.015), (0.25, 0.19), (0.5, 0.5), (0.75, 0.81), (1, 0.97)],
                saturation: 0.88, contrast: 1.12,
                red: (0.9, 0.04, 0.0), green: (0.02, 1.0, 0.04), blue: (0.0, 0.08, 1.07),
                bias: (-0.02, 0.015, 0.035),
                bloomIntensity: 0.3, bloomRadius: 9,
                halationIntensity: 0.18, halationColor: (0.5, 0.9, 1.0),
                flashPop: 0.12, chromaticAberration: 0.002, vignette: 0.7,
                grainAmount: 0.16, grainChroma: 0.18, grainSize: 1.4, sharpen: 0.5
            )
        case .partyFlash:
            CCDRecipe(
                whiteBalance: 6900, tint: 8, exposure: 0.25,
                curve: [(0, 0.0), (0.18, 0.06), (0.5, 0.55), (0.8, 0.95), (1, 1)],
                saturation: 1.2, contrast: 1.25,
                red: (1.06, 0.0, 0.0), green: (0.0, 0.98, 0.0), blue: (0.0, 0.0, 1.0),
                bias: (0.01, -0.01, 0.01),
                bloomIntensity: 0.55, bloomRadius: 9,
                halationIntensity: 0.2, halationColor: (1.0, 0.8, 0.7),
                flashPop: 0.5, chromaticAberration: 0.0024, vignette: 1.1,
                grainAmount: 0.18, grainChroma: 0.25, grainSize: 1.3, sharpen: 0.7
            )
        case .photobooth:
            CCDRecipe(
                whiteBalance: 5400, tint: -18, exposure: 0.2,
                curve: [(0, 0.05), (0.25, 0.26), (0.5, 0.54), (0.75, 0.8), (1, 0.95)],
                saturation: 0.8, contrast: 0.95,
                red: (0.96, 0.04, 0.0), green: (0.02, 1.02, 0.02), blue: (0.0, 0.04, 0.95),
                bias: (0.0, 0.02, 0.01),
                bloomIntensity: 0.6, bloomRadius: 16,
                halationIntensity: 0.15, halationColor: (0.85, 1.0, 0.9),
                flashPop: 0.2, chromaticAberration: 0.0012, vignette: 0.45,
                grainAmount: 0.12, grainChroma: 0.1, grainSize: 1.6, sharpen: 0.15
            )
        case .webcam03:
            CCDRecipe(
                whiteBalance: 6200, tint: -6, exposure: 0.1,
                curve: [(0, 0.02), (0.25, 0.18), (0.5, 0.5), (0.75, 0.84), (1, 0.98)],
                saturation: 0.75, contrast: 1.15,
                red: (0.97, 0.03, 0.0), green: (0.03, 1.0, 0.0), blue: (0.0, 0.05, 0.98),
                bias: (0.0, 0.01, 0.02),
                bloomIntensity: 0.25, bloomRadius: 6,
                halationIntensity: 0.1, halationColor: (0.9, 0.95, 1.0),
                flashPop: 0.05, chromaticAberration: 0.003, vignette: 0.6,
                grainAmount: 0.2, grainChroma: 0.45, grainSize: 1.2, sharpen: 0.9,
                lowResolution: 0.3
            )
        }
    }
}

/// All numbers that define one simulated 2004 CCD camera.
struct CCDRecipe: Sendable {
    typealias RGB = (CGFloat, CGFloat, CGFloat)

    /// Source illuminant for CITemperatureAndTint. Values above 6500 warm the image, below cool it.
    var whiteBalance: CGFloat
    var tint: CGFloat
    var exposure: Float
    /// Five tone-curve control points (input, output).
    var curve: [(CGFloat, CGFloat)]
    var saturation: Float
    var contrast: Float
    var red: RGB
    var green: RGB
    var blue: RGB
    var bias: RGB
    var bloomIntensity: Float
    var bloomRadius: Float
    var halationIntensity: CGFloat
    var halationColor: RGB
    var flashPop: CGFloat
    var chromaticAberration: CGFloat
    var vignette: Float
    var grainAmount: CGFloat
    var grainChroma: CGFloat
    var grainSize: CGFloat
    var sharpen: Float
    /// Below 1 the image is rendered at this fraction of its size and scaled back up (webcam look).
    var lowResolution: CGFloat = 1
}

// MARK: - Date stamp

enum DateStampMode: String, CaseIterable, Sendable {
    case off
    case y2004
    case today

    var next: DateStampMode {
        switch self {
        case .off: .y2004
        case .y2004: .today
        case .today: .off
        }
    }

    func text(for date: Date) -> String? {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        let month = parts.month ?? 12
        let day = parts.day ?? 12
        switch self {
        case .off:
            return nil
        case .y2004:
            return String(format: "'04 %02d %02d", month, day)
        case .today:
            let year = (parts.year ?? 2004) % 100
            return String(format: "'%02d %02d %02d", year, month, day)
        }
    }
}

struct RenderOptions: Sendable {
    var preset: CCDPreset
    var dateStamp: DateStampMode
    var watermark: Bool
    var date: Date = Date()
    /// Effect strength from 0 (original) to 1 (full preset). Date stamp and watermark stay at full strength.
    var intensity: Double = 1
    /// Shifts the grain pattern; the live viewfinder changes it every frame so grain "dances" like real sensor noise.
    var grainOffset: CGPoint = .zero
}

// MARK: - Engine

/// GPU-backed CoreImage pipeline that turns a modern photo into a 2004 CCD digital camera shot.
final class CCDFilterEngine: @unchecked Sendable {
    static let shared = CCDFilterEngine()

    /// 5-megapixel class output (2592 x 1944), authentic to 2004 compacts.
    static let exportMaxPixel = 2592
    static let previewMaxPixel = 1280

    private let context: CIContext
    private let srgb: CGColorSpace

    private init() {
        srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        // A gamma-encoded working space makes the blend modes and tone curves behave like
        // the in-camera processing of the era (and like Photoshop), rather than linear-light math.
        context = CIContext(options: [
            .workingColorSpace: srgb,
            .outputColorSpace: srgb,
            .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
            .cacheIntermediates: false
        ])
    }

    // MARK: Decoding

    /// Decodes and downsamples JPEG/HEIC/PNG data, applying EXIF orientation.
    static func decode(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// High-quality Lanczos downscale used to build the fast preview source.
    func downscaled(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxPixelSize else { return image }
        let scale = CGFloat(maxPixelSize) / CGFloat(longest)
        let filter = CIFilter.lanczosScaleTransform()
        filter.inputImage = CIImage(cgImage: image)
        filter.scale = Float(scale)
        filter.aspectRatio = 1
        guard let output = filter.outputImage else { return nil }
        let rect = output.extent.integral
        return context.createCGImage(output, from: rect, format: .RGBA8, colorSpace: srgb)
    }

    // MARK: Rendering

    func renderCGImage(_ source: CGImage, options: RenderOptions) -> CGImage? {
        let output = process(CIImage(cgImage: source), options: options)
        return context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: srgb)
    }

    func renderJPEG(_ source: CGImage, options: RenderOptions, quality: CGFloat = 0.92) -> Data? {
        let output = process(CIImage(cgImage: source), options: options)
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: output, colorSpace: srgb, options: [key: quality])
    }

    func makeCGImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: srgb)
    }

    /// Renders a CIImage into a video frame buffer (used by the before/after clip exporter).
    func render(_ image: CIImage, to buffer: CVPixelBuffer) {
        let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        context.render(image, to: buffer, bounds: bounds, colorSpace: srgb)
    }

    // MARK: Pipeline

    func process(_ input: CIImage, options: RenderOptions) -> CIImage {
        let origin = input.extent.origin
        var image = input.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        let extent = image.extent
        let longest = max(extent.width, extent.height)
        // Effects are authored against a 1600 px reference so preview and export match.
        let scale = max(longest / 1600, 0.25)
        let recipe = options.preset.recipe
        let original = image
        let strength = min(max(options.intensity, 0), 1)

        if recipe.lowResolution < 0.99 {
            let factor = max(recipe.lowResolution, 0.05)
            image = image.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: factor, y: factor))
                .transformed(by: CGAffineTransform(scaleX: 1 / factor, y: 1 / factor))
                .cropped(to: extent)
        }
        image = whiteBalance(image, recipe: recipe)
        image = exposureAndColor(image, recipe: recipe)
        image = toneCurve(image, points: recipe.curve)
        image = colorMatrix(image, recipe: recipe)
        image = flashPop(image, extent: extent, amount: recipe.flashPop)
        image = halation(image, extent: extent, recipe: recipe, scale: scale)
        image = bloom(image, extent: extent, recipe: recipe, scale: scale)
        image = chromaticAberration(image, extent: extent, amount: recipe.chromaticAberration)
        image = ccdSharpen(image, recipe: recipe, scale: scale)
        image = vignette(image, extent: extent, amount: recipe.vignette)
        image = image.applyingFilter("CIColorClamp").cropped(to: extent)
        if strength < 0.999 {
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = original
            mix.targetImage = image
            mix.time = Float(strength)
            image = (mix.outputImage ?? image).cropped(to: extent)
        }
        image = overlayStamps(on: image, extent: extent, options: options)
        image = grain(image, extent: extent, recipe: recipe, scale: scale, strength: CGFloat(strength), offset: options.grainOffset)
        return image.cropped(to: extent)
    }

    private func whiteBalance(_ image: CIImage, recipe: CCDRecipe) -> CIImage {
        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = image
        filter.neutral = CIVector(x: recipe.whiteBalance, y: recipe.tint)
        filter.targetNeutral = CIVector(x: 6500, y: 0)
        return filter.outputImage ?? image
    }

    private func exposureAndColor(_ image: CIImage, recipe: CCDRecipe) -> CIImage {
        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = image
        exposure.ev = recipe.exposure

        let controls = CIFilter.colorControls()
        controls.inputImage = exposure.outputImage ?? image
        controls.saturation = recipe.saturation
        controls.contrast = recipe.contrast
        controls.brightness = 0
        return controls.outputImage ?? image
    }

    private func toneCurve(_ image: CIImage, points: [(CGFloat, CGFloat)]) -> CIImage {
        guard points.count == 5 else { return image }
        let filter = CIFilter.toneCurve()
        filter.inputImage = image
        filter.point0 = CGPoint(x: points[0].0, y: points[0].1)
        filter.point1 = CGPoint(x: points[1].0, y: points[1].1)
        filter.point2 = CGPoint(x: points[2].0, y: points[2].1)
        filter.point3 = CGPoint(x: points[3].0, y: points[3].1)
        filter.point4 = CGPoint(x: points[4].0, y: points[4].1)
        return filter.outputImage ?? image
    }

    private func colorMatrix(_ image: CIImage, recipe: CCDRecipe) -> CIImage {
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.rVector = CIVector(x: recipe.red.0, y: recipe.red.1, z: recipe.red.2, w: 0)
        filter.gVector = CIVector(x: recipe.green.0, y: recipe.green.1, z: recipe.green.2, w: 0)
        filter.bVector = CIVector(x: recipe.blue.0, y: recipe.blue.1, z: recipe.blue.2, w: 0)
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        filter.biasVector = CIVector(x: recipe.bias.0, y: recipe.bias.1, z: recipe.bias.2, w: 0)
        return filter.outputImage ?? image
    }

    /// Simulates an on-camera xenon/halogen flash: a hot center that falls off toward the edges.
    private func flashPop(_ image: CIImage, extent: CGRect, amount: CGFloat) -> CIImage {
        guard amount > 0 else { return image }
        let longest = max(extent.width, extent.height)
        let gradient = CIFilter.radialGradient()
        gradient.center = CGPoint(x: extent.midX, y: extent.minY + extent.height * 0.56)
        gradient.radius0 = 0
        gradient.radius1 = Float(longest * 0.62)
        gradient.color0 = CIColor(red: amount, green: amount * 0.97, blue: amount * 0.9)
        gradient.color1 = CIColor(red: 0, green: 0, blue: 0)
        guard let light = gradient.outputImage?.cropped(to: extent) else { return image }

        let screen = CIFilter.screenBlendMode()
        screen.inputImage = light
        screen.backgroundImage = image
        return screen.outputImage?.cropped(to: extent) ?? image
    }

    /// Red/orange glow that bleeds around bright highlights, like light scattering in the sensor stack.
    private func halation(_ image: CIImage, extent: CGRect, recipe: CCDRecipe, scale: CGFloat) -> CIImage {
        guard recipe.halationIntensity > 0 else { return image }
        let threshold = CIFilter.toneCurve()
        threshold.inputImage = image
        threshold.point0 = CGPoint(x: 0, y: 0)
        threshold.point1 = CGPoint(x: 0.55, y: 0)
        threshold.point2 = CGPoint(x: 0.75, y: 0.25)
        threshold.point3 = CGPoint(x: 0.9, y: 0.7)
        threshold.point4 = CGPoint(x: 1, y: 1)
        guard let highlights = threshold.outputImage else { return image }

        let blurred = highlights
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(18 * scale))
            .cropped(to: extent)

        let i = recipe.halationIntensity
        let tint = CIFilter.colorMatrix()
        tint.inputImage = blurred
        tint.rVector = CIVector(x: recipe.halationColor.0 * i, y: 0, z: 0, w: 0)
        tint.gVector = CIVector(x: 0, y: recipe.halationColor.1 * i, z: 0, w: 0)
        tint.bVector = CIVector(x: 0, y: 0, z: recipe.halationColor.2 * i, w: 0)
        tint.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let glow = tint.outputImage else { return image }

        let screen = CIFilter.screenBlendMode()
        screen.inputImage = glow
        screen.backgroundImage = image
        return screen.outputImage?.cropped(to: extent) ?? image
    }

    private func bloom(_ image: CIImage, extent: CGRect, recipe: CCDRecipe, scale: CGFloat) -> CIImage {
        guard recipe.bloomIntensity > 0 else { return image }
        let filter = CIFilter.bloom()
        filter.inputImage = image.clampedToExtent()
        filter.radius = recipe.bloomRadius * Float(scale)
        filter.intensity = recipe.bloomIntensity
        return filter.outputImage?.cropped(to: extent) ?? image
    }

    /// Cheap-lens lateral chromatic aberration: red scaled out, blue scaled in, recombined per channel.
    private func chromaticAberration(_ image: CIImage, extent: CGRect, amount: CGFloat) -> CIImage {
        guard amount > 0 else { return image }
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let clamped = image.clampedToExtent()

        func scaled(_ factor: CGFloat) -> CIImage {
            let transform = CGAffineTransform(translationX: -center.x, y: -center.y)
                .concatenating(CGAffineTransform(scaleX: factor, y: factor))
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            return clamped.transformed(by: transform).cropped(to: extent)
        }

        func channel(_ source: CIImage, r: CGFloat, g: CGFloat, b: CGFloat) -> CIImage {
            let filter = CIFilter.colorMatrix()
            filter.inputImage = source
            filter.rVector = CIVector(x: r, y: 0, z: 0, w: 0)
            filter.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
            filter.bVector = CIVector(x: 0, y: 0, z: b, w: 0)
            filter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            filter.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            return filter.outputImage ?? source
        }

        let red = channel(scaled(1 + amount), r: 1, g: 0, b: 0)
        let green = channel(image, r: 0, g: 1, b: 0)
        let blue = channel(scaled(1 - amount), r: 0, g: 0, b: 1)

        // Each layer is opaque with only one non-zero channel, so a per-pixel maximum
        // reassembles the RGB image without any alpha accumulation.
        let redGreen = CIFilter.maximumCompositing()
        redGreen.inputImage = red
        redGreen.backgroundImage = green
        guard let rg = redGreen.outputImage else { return image }

        let all = CIFilter.maximumCompositing()
        all.inputImage = blue
        all.backgroundImage = rg
        return all.outputImage?.cropped(to: extent) ?? image
    }

    /// Small CCD sensors + aggressive in-camera sharpening = that crunchy 2004 micro-contrast.
    private func ccdSharpen(_ image: CIImage, recipe: CCDRecipe, scale: CGFloat) -> CIImage {
        guard recipe.sharpen > 0 else { return image }
        let filter = CIFilter.sharpenLuminance()
        filter.inputImage = image
        filter.sharpness = recipe.sharpen
        filter.radius = Float(max(1.2 * scale, 0.8))
        return filter.outputImage ?? image
    }

    private func vignette(_ image: CIImage, extent: CGRect, amount: Float) -> CIImage {
        guard amount > 0 else { return image }
        let filter = CIFilter.vignetteEffect()
        filter.inputImage = image
        filter.center = CGPoint(x: extent.midX, y: extent.midY)
        filter.radius = Float(max(extent.width, extent.height) * 0.5)
        filter.intensity = amount
        filter.falloff = 0.75
        return filter.outputImage?.cropped(to: extent) ?? image
    }

    /// Luma + chroma sensor noise, blended with soft light so it lives mostly in the midtones.
    private func grain(
        _ image: CIImage,
        extent: CGRect,
        recipe: CCDRecipe,
        scale: CGFloat,
        strength: CGFloat,
        offset: CGPoint
    ) -> CIImage {
        let a = recipe.grainAmount * strength
        guard a > 0.001, let random = CIFilter.randomGenerator().outputImage else { return image }
        let c = min(max(recipe.grainChroma, 0), 1)
        let size = max(recipe.grainSize * scale, 1)

        let matrix = CIFilter.colorMatrix()
        // CIRandomGenerator randomises alpha too; reading it as premultiplied colour would blow
        // pixels out to pure speckle, so make it opaque before the matrix touches it.
        let opaqueNoise = random
            .transformed(by: CGAffineTransform(translationX: offset.x, y: offset.y))
            .transformed(by: CGAffineTransform(scaleX: size, y: size))
            .settingAlphaOne(in: extent)
        matrix.inputImage = opaqueNoise
        matrix.rVector = CIVector(x: a * c, y: a * (1 - c), z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: a, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: a * (1 - c), z: a * c, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        matrix.biasVector = CIVector(x: 0.5 - a / 2, y: 0.5 - a / 2, z: 0.5 - a / 2, w: 1)
        guard let noise = matrix.outputImage?.cropped(to: extent) else { return image }

        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = noise
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    // MARK: Date stamp & watermark

    private func overlayStamps(on image: CIImage, extent: CGRect, options: RenderOptions) -> CIImage {
        var result = image
        let shortSide = min(extent.width, extent.height)
        let margin = shortSide * 0.045

        if let text = options.dateStamp.text(for: options.date),
           let stamp = Self.makeGlowText(
               text,
               fontNames: ["DBLCDTempBlack", "Menlo-Bold", "Courier-Bold"],
               size: shortSide * 0.062,
               color: CGColor(srgbRed: 1.0, green: 0.62, blue: 0.22, alpha: 1),
               glow: CGColor(srgbRed: 1.0, green: 0.28, blue: 0.04, alpha: 0.95),
               glowRadius: shortSide * 0.018
           ) {
            let stampImage = CIImage(cgImage: stamp)
            let position = CGAffineTransform(
                translationX: extent.maxX - stampImage.extent.width - margin * 0.6,
                y: extent.minY + margin * 0.6
            )
            let placed = stampImage.transformed(by: position)
            // Extra soft bloom so the LCD digits look burned into the CCD exposure.
            let halo = placed.clampedToExtent()
                .applyingGaussianBlur(sigma: Double(shortSide * 0.006))
                .cropped(to: placed.extent.insetBy(dx: -shortSide * 0.03, dy: -shortSide * 0.03))
            let screen = CIFilter.screenBlendMode()
            screen.inputImage = halo
            screen.backgroundImage = result
            result = (screen.outputImage ?? result).cropped(to: extent)
            result = placed.composited(over: result).cropped(to: extent)
        }

        if options.watermark,
           let mark = Self.makeGlowText(
               "CCD2004",
               fontNames: ["Menlo-Bold", "Courier-Bold"],
               size: shortSide * 0.03,
               color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.62),
               glow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45),
               glowRadius: shortSide * 0.006
           ) {
            let markImage = CIImage(cgImage: mark)
            let placed = markImage.transformed(by: CGAffineTransform(
                translationX: extent.minX + margin * 0.6,
                y: extent.minY + margin * 0.6
            ))
            result = placed.composited(over: result).cropped(to: extent)
        }
        return result
    }

    private static let textCacheLock = NSLock()
    private static var textCache: [String: CGImage] = [:]

    /// Cached wrapper: the live viewfinder draws the same date stamp every frame.
    static func makeGlowText(
        _ text: String,
        fontNames: [String],
        size: CGFloat,
        color: CGColor,
        glow: CGColor,
        glowRadius: CGFloat
    ) -> CGImage? {
        let key = "\(text)|\(fontNames.first ?? "")|\(Int(size.rounded()))|\(Int(glowRadius.rounded()))|\(color.alpha)"
        textCacheLock.lock()
        if let cached = textCache[key] {
            textCacheLock.unlock()
            return cached
        }
        textCacheLock.unlock()
        let image = renderGlowText(text, fontNames: fontNames, size: size, color: color, glow: glow, glowRadius: glowRadius)
        if let image {
            textCacheLock.lock()
            if textCache.count > 64 { textCache.removeAll() }
            textCache[key] = image
            textCacheLock.unlock()
        }
        return image
    }

    /// Thread-safe CoreText + CoreGraphics renderer for glowing LCD text.
    private static func renderGlowText(
        _ text: String,
        fontNames: [String],
        size: CGFloat,
        color: CGColor,
        glow: CGColor,
        glowRadius: CGFloat
    ) -> CGImage? {
        guard size > 1 else { return nil }
        let font = resolveFont(names: fontNames, size: size)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let padding = ceil(glowRadius * 2.5) + 2
        let width = Int(ceil(textWidth + padding * 2))
        let height = Int(ceil(ascent + descent + padding * 2))
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let baseline = CGPoint(x: padding, y: padding + descent)

        // Wide outer glow, tighter inner glow, then the crisp core.
        ctx.setShadow(offset: .zero, blur: glowRadius * 2, color: glow)
        ctx.textPosition = baseline
        CTLineDraw(line, ctx)
        ctx.setShadow(offset: .zero, blur: glowRadius * 0.7, color: glow)
        ctx.textPosition = baseline
        CTLineDraw(line, ctx)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.textPosition = baseline
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    private static func resolveFont(names: [String], size: CGFloat) -> CTFont {
        for name in names {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            let resolved = CTFontCopyPostScriptName(font) as String
            if resolved == name {
                return font
            }
        }
        return CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }
}
