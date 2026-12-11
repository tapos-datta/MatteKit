import CoreImage
import Testing
@testable import MatteKit

@Suite("Blur-Fusion accuracy")
struct BlurFusionAccuracyTests {
    /// The GPU pipeline matches the CPU reference, borders included.
    @Test(arguments: [(64, 48, 15, Float(1.0)), (200, 120, 31, Float(1.0)), (200, 120, 31, Float(2.0)), (64, 48, 15, Float(3.5))])
    func matchesCPUReference(width: Int, height: Int, largeKernel: Int, colorExponent: Float) async throws {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .smoothTexture)
        let composite = scene.composite
        let processor = try MatteProcessor()
        // The reference covers the color estimation alone.
        let configuration = MatteConfiguration(
            colorEstimation: .blurFusion,
            edgeTint: 0.0,
            largeBlurSize: .pixels(largeKernel),
            smallBlurSize: 7,
            largePassScale: 1.0,
            colorMaskExponent: colorExponent
        )

        let result = try await processor.refine(
            image: SceneFactory.makeImage(composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )
        let gpuPixels = Readback.linearPremultipliedPixels(result.image)
        let referencePixels = BlurFusionReference.estimate(
            color: composite,
            alpha: scene.alpha,
            width: width,
            height: height,
            largeKernel: largeKernel,
            smallKernel: 7,
            colorExponent: colorExponent
        )

        var maximumDifference: Float = 0
        for (gpu, reference) in zip(gpuPixels, referencePixels) {
            maximumDifference = max(maximumDifference, maximumAbsoluteDifference(gpu, reference))
        }
        #expect(gpuPixels.count == referencePixels.count)
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
    }

    /// Refinement recovers the true foreground color much better than the raw image does.
    @Test(arguments: [
        (BackgroundKind.greenScreen, Float(1.0)),
        (BackgroundKind.smoothTexture, Float(1.0)),
        (BackgroundKind.greenScreen, Float(0.5)),
    ])
    func recoversForegroundColor(background: BackgroundKind, largePassScale: Float) async throws {
        let width = 256
        let height = 256
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: background)
        let composite = scene.composite
        let processor = try MatteProcessor()
        var configuration = MatteConfiguration.photo
        configuration.largePassScale = largePassScale

        let result = try await processor.refine(
            image: SceneFactory.makeImage(composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )
        let refined = Readback.linearPremultipliedPixels(result.image)

        var refinedError: Float = 0
        var baselineError: Float = 0
        var weightSum: Float = 0
        for index in 0..<(width * height) {
            let alpha = scene.alpha[index]
            guard alpha > 0.05, alpha < 0.95 else { continue }
            let pixel = refined[index]
            let estimate = SIMD3(pixel.x, pixel.y, pixel.z) / max(pixel.w, 1e-5)
            let truth = scene.foreground[index]
            refinedError += alpha * meanAbsolute(estimate - truth)
            baselineError += alpha * meanAbsolute(composite[index] - truth)
            weightSum += alpha
        }
        refinedError /= weightSum
        baselineError /= weightSum
        print("background \(background), scale \(largePassScale): refined \(refinedError), baseline \(baselineError)")
        #expect(refinedError < 0.5 * baselineError, "refined \(refinedError), baseline \(baselineError)")
    }

    /// A mask exponent above 1 changes only the colors: the cutout alpha is still the mask.
    @Test func colorExponentKeepsMaskAsAlpha() async throws {
        let width = 128
        let height = 96
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .smoothTexture)
        let processor = try MatteProcessor()
        var configuration = MatteConfiguration.photo
        configuration.colorEstimation = .blurFusion
        configuration.colorMaskExponent = 2.0
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )
        let alpha = MaskFixtures.outputAlpha(result.image)
        var maximumDifference: Float = 0
        for (output, input) in zip(alpha, scene.alpha) {
            maximumDifference = max(maximumDifference, abs(output - MaskFixtures.halfRounded(input)))
        }
        #expect(maximumDifference < 0.002, "maximum difference \(maximumDifference)")
    }

    /// Exponents outside 1...4 clamp: 0.5 gives exactly the output of 1.0, and 9.0 that of 4.0.
    @Test func colorExponentClampsToRange() async throws {
        let width = 64
        let height = 48
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let processor = try MatteProcessor()
        func pixels(_ exponent: Float) async throws -> [SIMD4<Float>] {
            var configuration = MatteConfiguration.photo
            configuration.colorEstimation = .blurFusion
            configuration.colorMaskExponent = exponent
            let result = try await processor.refine(
                image: SceneFactory.makeImage(scene.composite, width: width, height: height),
                mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
                configuration: configuration
            )
            return Readback.linearPremultipliedPixels(result.image)
        }
        let low = try await pixels(0.5)
        let one = try await pixels(1.0)
        let high = try await pixels(9.0)
        let four = try await pixels(4.0)
        #expect(low == one)
        #expect(high == four)
        #expect(MatteConfiguration(colorMaskExponent: .nan).resolvedColorMaskExponent == 1.0)
    }

    /// With a mask whose alpha is too high near the edge (dilated by 2 px), exponent 2 moves the visible colors
    /// of the soft band closer to the true foreground than exponent 1 does. Measured: about 21–24 % lower error.
    /// It does not help a blurred low-resolution mask, whose alpha is also too low in places: there exponent 2
    /// was about 10 % worse.
    @Test(arguments: [BackgroundKind.greenScreen, .smoothTexture])
    func colorExponentReducesHaloOfWideMask(background: BackgroundKind) async throws {
        let width = 256
        let height = 256
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: background)
        let wideMask = MorphologyReference.extremeSeparable(scene.alpha, width: width, height: height, radius: 2, useMinimum: false)
        let processor = try MatteProcessor()
        func haloError(_ exponent: Float) async throws -> Float {
            var configuration = MatteConfiguration.photo
            configuration.colorEstimation = .blurFusion
            configuration.colorMaskExponent = exponent
            let result = try await processor.refine(
                image: SceneFactory.makeImage(scene.composite, width: width, height: height),
                mask: SceneFactory.makeMask(wideMask, width: width, height: height),
                configuration: configuration
            )
            let pixels = Readback.linearPremultipliedPixels(result.image)
            var error: Float = 0
            var weightSum: Float = 0
            for index in pixels.indices {
                let pixel = pixels[index]
                guard pixel.w > 0.05, pixel.w < 0.95 else { continue }
                let estimate = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
                error += pixel.w * meanAbsolute(estimate - scene.foreground[index])
                weightSum += pixel.w
            }
            return error / weightSum
        }
        let linear = try await haloError(1.0)
        let squared = try await haloError(2.0)
        print("dilated mask, \(background): exponent 1 \(linear), exponent 2 \(squared)")
        #expect(squared < 0.85 * linear, "exponent 1 \(linear), exponent 2 \(squared)")
    }

    private func meanAbsolute(_ value: SIMD3<Float>) -> Float {
        (abs(value.x) + abs(value.y) + abs(value.z)) / 3
    }
}
