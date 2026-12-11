import CoreImage
import Foundation
import Testing
@testable import MatteKit

/// Opt-in tests on real photos. They run only when `MATTEKIT_SAMPLE_PHOTOS` lists photo paths.
@Suite(
    "Sample photos",
    .enabled(if: !TestEnvironment.samplePhotoPaths.isEmpty, "Set MATTEKIT_SAMPLE_PHOTOS to run"),
    .disabled(if: TestEnvironment.isSimulator, TestEnvironment.visionUnavailableReason)
)
struct SamplePhotoTests {
    /// Short side of the scaled test copy; keeps the CPU erosion fast.
    static let testShortSide: CGFloat = 800

    /// The guided filter may change the mask only near its edges: pixels deep inside the subject stay opaque
    /// and pixels deep in the background stay transparent, even where subject and background colors match.
    @Test(arguments: TestEnvironment.samplePhotoPaths)
    func guidedFilterChangesOnlyTheEdgeBand(path: String) async throws {
        let scaled = try Self.scaledPhoto(path)
        let width = Int(scaled.extent.width)
        let height = Int(scaled.extent.height)

        let processor = try MatteProcessor()
        let mask = try await VisionMaskProvider(target: .person(quality: .accurate)).mask(for: scaled)
        let plain = MaskFixtures.outputAlpha(try await processor.refine(image: scaled, mask: mask).image)

        var configuration = MatteConfiguration.photo
        configuration.maskRefinement = .guidedFilter()
        let guided = MaskFixtures.outputAlpha(try await processor.refine(image: scaled, mask: mask, configuration: configuration).image)

        let radius = GuidedFilterPlan(radius: nil, epsilon: 0.0001, width: width, height: height).guideRadius
        let interior = MorphologyReference.extremeSeparable(plain, width: width, height: height, radius: radius, useMinimum: true)
        let exterior = MorphologyReference.extremeSeparable(plain, width: width, height: height, radius: radius, useMinimum: false)
        var holes = 0
        var haze = 0
        for index in plain.indices {
            if interior[index] > 0.999, guided[index] < 0.99 { holes += 1 }
            if exterior[index] < 0.001, guided[index] > 0.01 { haze += 1 }
        }
        print("\(URL(fileURLWithPath: path).lastPathComponent): holes \(holes), haze \(haze) of \(plain.count) pixels")
        #expect(holes == 0, "pixels inside the subject made transparent")
        #expect(haze == 0, "background pixels made visible")
    }

    /// On real hair, a color mask exponent of 2 leaves less background color in the soft band than 1.
    ///
    /// Halo score per band pixel: the projection of (F − S) onto (B − S), where S and B are local means of
    /// the opaque and the clear pixels around it. 0 means subject color, 1 means background color.
    @Test(arguments: TestEnvironment.samplePhotoPaths)
    func colorExponentReducesHalo(path: String) async throws {
        let scaled = try Self.scaledPhoto(path)
        let width = Int(scaled.extent.width)
        let height = Int(scaled.extent.height)
        let processor = try MatteProcessor()
        let mask = try await VisionMaskProvider(target: .person(quality: .accurate)).mask(for: scaled)

        var configuration = MatteConfiguration.photo
        configuration.colorEstimation = .blurFusion
        configuration.outputsForeground = true
        let linear = try await processor.refine(image: scaled, mask: mask, configuration: configuration)
        configuration.colorMaskExponent = 2.0
        let squared = try await processor.refine(image: scaled, mask: mask, configuration: configuration)

        let halo = HaloMeasure(image: scaled, referenceAlpha: MaskFixtures.outputAlpha(linear.image))
        func haloScore(_ result: MatteResult) throws -> Float {
            try halo.meanScore(foreground: try #require(result.foreground), shownAlpha: halo.referenceAlpha)
        }
        let linearScore = try haloScore(linear)
        let squaredScore = try haloScore(squared)
        print("\(URL(fileURLWithPath: path).lastPathComponent): halo exponent 1 \(linearScore), exponent 2 \(squaredScore)")
        #expect(squaredScore < linearScore)
    }

    /// The Vision foreground-subject defaults (inward feather + exponent 2) leave less visible background
    /// color at the edge than `.photo` with the same mask.
    @Test(arguments: TestEnvironment.samplePhotoPaths)
    func visionForegroundDefaultsReduceVisibleHalo(path: String) async throws {
        let scaled = try Self.scaledPhoto(path)
        let processor = try MatteProcessor()
        let provider = VisionMaskProvider(target: .foregroundSubjects)
        let mask = try await provider.mask(for: scaled)

        var photo = MatteConfiguration.photo
        photo.outputsForeground = true
        var recommended = provider.recommendedConfiguration
        recommended.outputsForeground = true
        let plain = try await processor.refine(image: scaled, mask: mask, configuration: photo)
        let tuned = try await processor.refine(image: scaled, mask: mask, configuration: recommended)

        let halo = HaloMeasure(image: scaled, referenceAlpha: MaskFixtures.outputAlpha(plain.image))
        let plainHalo = try halo.visibleHalo(foreground: try #require(plain.foreground), shownAlpha: MaskFixtures.outputAlpha(plain.image))
        let tunedHalo = try halo.visibleHalo(foreground: try #require(tuned.foreground), shownAlpha: MaskFixtures.outputAlpha(tuned.image))
        print("\(URL(fileURLWithPath: path).lastPathComponent): visible halo .photo \(plainHalo), Vision foreground defaults \(tunedHalo)")
        #expect(tunedHalo < plainHalo)
    }

    /// The photo scaled to `testShortSide`, at the origin, with whole-pixel extent.
    static func scaledPhoto(_ path: String) throws -> CIImage {
        let photo = try #require(CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]))
        let scale = testShortSide / min(photo.extent.width, photo.extent.height)
        let image = photo.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .cropped(to: CGRect(x: 0, y: 0, width: image.extent.width.rounded(.down), height: image.extent.height.rounded(.down)))
    }

    /// Full-size cutouts with Vision masks produce finite pixels at the photo size.
    @Test(arguments: TestEnvironment.samplePhotoPaths)
    func cutoutKeepsSizeAndFinitePixels(path: String) async throws {
        let photo = try #require(CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]))
        let processor = try MatteProcessor()
        var configuration = MatteConfiguration.photo
        configuration.outputsForeground = true
        let result = try await processor.cutout(
            image: photo,
            provider: VisionMaskProvider(target: .person(quality: .accurate)),
            configuration: configuration
        )
        #expect(result.image.extent == photo.extent)
        let cgImage = try result.cgImage()
        #expect(cgImage.width == Int(photo.extent.width) && cgImage.height == Int(photo.extent.height))
        #expect(result.foreground != nil)
    }
}

/// Halo measure on real photos, without a true foreground.
///
/// Per pixel: the projection of (F − S) onto (B − S), where S and B are local means of the opaque and the
/// clear pixels of `referenceAlpha`. 0 means subject color, 1 means background color.
struct HaloMeasure {
    let referenceAlpha: [Float]
    private let width: Int
    private let height: Int
    private let subject: [SIMD4<Float>]
    private let background: [SIMD4<Float>]

    init(image: CIImage, referenceAlpha: [Float]) {
        self.referenceAlpha = referenceAlpha
        width = Int(image.extent.width)
        height = Int(image.extent.height)
        let color = Readback.linearPremultipliedPixels(image)
        let kernel = max(15, min(width, height) / 20) | 1
        func localMean(_ select: (Float) -> Bool) -> [SIMD4<Float>] {
            let weighted = color.indices.map { index -> SIMD4<Float> in
                select(referenceAlpha[index]) ? SIMD4(color[index].x, color[index].y, color[index].z, 1) : .zero
            }
            return BlurFusionReference.boxBlur(weighted, width: Int(image.extent.width), height: Int(image.extent.height), kernel: kernel)
        }
        subject = localMean { $0 > 0.98 }
        background = localMean { $0 < 0.02 }
    }

    /// Scores of the pixels whose reference alpha is soft and that have both opaque and clear neighbors.
    private func scores(foreground: CIImage) -> [(index: Int, score: Float)] {
        let pixels = Readback.linearPremultipliedPixels(foreground)
        var output: [(Int, Float)] = []
        for index in referenceAlpha.indices where referenceAlpha[index] > 0.02 && referenceAlpha[index] < 0.98 {
            guard subject[index].w > 0.05, background[index].w > 0.05 else { continue }
            let subjectMean = SIMD3(subject[index].x, subject[index].y, subject[index].z) / subject[index].w
            let backgroundMean = SIMD3(background[index].x, background[index].y, background[index].z) / background[index].w
            let direction = backgroundMean - subjectMean
            let pixel = SIMD3(pixels[index].x, pixels[index].y, pixels[index].z)
            output.append((index, ((pixel - subjectMean) * direction).sum() / max((direction * direction).sum(), 0.001)))
        }
        return output
    }

    /// Mean score over soft pixels with 0.05 < alpha < 0.7, weighted by `shownAlpha`.
    func meanScore(foreground: CIImage, shownAlpha: [Float]) throws -> Float {
        var sum: Float = 0
        var weight: Float = 0
        for (index, score) in scores(foreground: foreground) where referenceAlpha[index] > 0.05 && referenceAlpha[index] < 0.7 {
            sum += score * shownAlpha[index]
            weight += shownAlpha[index]
        }
        return sum / max(weight, 1e-6)
    }

    /// Background-ward color times shown alpha, averaged over the soft pixels: what a viewer sees as halo.
    func visibleHalo(foreground: CIImage, shownAlpha: [Float]) throws -> Float {
        let values = scores(foreground: foreground)
        return values.reduce(0) { $0 + max($1.score, 0) * shownAlpha[$1.index] } / Float(max(values.count, 1))
    }
}

