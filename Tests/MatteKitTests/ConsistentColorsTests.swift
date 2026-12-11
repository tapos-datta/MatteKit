import CoreImage
import Testing
@testable import MatteKit

@Suite("Consistent colors")
struct ConsistentColorsTests {
    /// The GPU pipeline matches the CPU reference, borders included.
    @Test(arguments: [(64, 48, BackgroundKind.smoothTexture, true), (64, 48, .greenScreen, false), (200, 120, .smoothTexture, true), (200, 120, .greenScreen, true)])
    func matchesCPUReference(width: Int, height: Int, background: BackgroundKind, protectsSubject: Bool) async throws {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: background)
        let composite = scene.composite
        // The reference covers the color estimation alone.
        var configuration = MatteConfiguration.photo
        configuration.colorEstimation = .consistent(protectsSubject: protectsSubject)
        configuration.edgeTint = 0.0
        let result = try await MatteProcessor().refine(
            image: SceneFactory.makeImage(composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )
        let gpuPixels = Readback.linearPremultipliedPixels(result.image)
        let referencePixels = ConsistentColorsReference.estimate(
            color: composite,
            alpha: scene.alpha,
            width: width,
            height: height,
            protectsSubject: protectsSubject
        )
        var maximumDifference: Float = 0
        for (gpu, reference) in zip(gpuPixels, referencePixels) {
            maximumDifference = max(maximumDifference, maximumAbsoluteDifference(gpu, reference))
        }
        #expect(gpuPixels.count == referencePixels.count)
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
    }

    /// A mask that is too thin is soft where the pixel is pure subject. Blur-Fusion then removes grey that is
    /// not there, which pushes a brown edge toward dark red; consistent colors keep it.
    @Test func thinMaskDoesNotOvershoot() async throws {
        let scene = Self.brownDiskOverGrey(width: 160, height: 120)
        let thinMask = MorphologyReference.extreme(scene.alpha, width: scene.width, height: scene.height, radius: 3, useMinimum: true)
        let pureSubject = scene.alpha.indices.filter { scene.alpha[$0] > 0.999 && thinMask[$0] > 0.05 && thinMask[$0] < 0.98 }
        #expect(pureSubject.count > 100)

        func largestChange(_ estimation: ColorEstimation) async throws -> Float {
            let colors = try await Self.foregroundColors(scene: scene, mask: thinMask, estimation: estimation)
            return pureSubject.map { maximumAbsoluteDifference(colors[$0], scene.composite[$0]) }.max() ?? 0
        }
        let consistent = try await largestChange(.consistent())
        let blurFusion = try await largestChange(.blurFusion)
        #expect(consistent < 0.02, "consistent \(consistent), blur fusion \(blurFusion)")
        #expect(blurFusion > 0.05, "the scene must show the Blur-Fusion defect; it changed by \(blurFusion)")
    }

    /// A strip of dark cloth between a bright wall and skin, where the mask is unsure (0.6). Blur-Fusion fills
    /// the strip with the nearby skin color; consistent colors keep the cloth, because a dark pixel is no mix
    /// of skin and a bright wall.
    @Test func darkSubjectWithSoftMaskKeepsItsColor() async throws {
        let width = 120
        let height = 80
        let wall = SIMD3<Float>(0.7, 0.7, 0.7)
        let skin = SIMD3<Float>(0.6, 0.4, 0.3)
        let cloth = SIMD3<Float>(0.03, 0.02, 0.025)
        var color = [SIMD3<Float>]()
        var mask = [Float]()
        var unsureCloth: [Int] = []
        for y in 0..<height {
            for x in 0..<width {
                if x < 40 {
                    color.append(wall)
                    mask.append(0)
                } else if x < 52 {
                    color.append(cloth)
                    mask.append(0.6)
                    unsureCloth.append(y * width + x)
                } else {
                    color.append(skin)
                    mask.append(1)
                }
            }
        }
        let scene = SyntheticScene(width: width, height: height, foreground: color, background: color, alpha: mask)

        func meanChange(_ estimation: ColorEstimation) async throws -> Float {
            let colors = try await Self.foregroundColors(scene: scene, mask: mask, estimation: estimation)
            let total = unsureCloth.reduce(Float(0)) { sum, index in
                let difference = colors[index] - cloth
                return sum + (abs(difference.x) + abs(difference.y) + abs(difference.z)) / 3
            }
            return total / Float(unsureCloth.count)
        }
        let consistent = try await meanChange(.consistent())
        let blurFusion = try await meanChange(.blurFusion)
        #expect(consistent < 0.02, "consistent \(consistent), blur fusion \(blurFusion)")
        #expect(blurFusion > 0.05, "the scene must show the Blur-Fusion defect; it changed by \(blurFusion)")
    }

    @Test func levelSizesHalveDownToOnePixel() {
        let sizes = PullPushFill.levelSizes(width: 5, height: 3).map { [$0.width, $0.height] }
        #expect(sizes == [[3, 2], [2, 1], [1, 1]])
        #expect(PullPushFill.levelSizes(width: 1, height: 1).isEmpty)
    }

    // MARK: - Helpers

    /// Brown disk with a soft 6 px edge over flat grey, linear colors.
    private static func brownDiskOverGrey(width: Int, height: Int) -> SyntheticScene {
        let brown = SIMD3<Float>(0.45, 0.25, 0.12)
        let grey = SIMD3<Float>(0.5, 0.5, 0.5)
        let radius = Float(min(width, height)) * 0.3
        var alpha = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                let deltaX = Float(x) + 0.5 - Float(width) / 2
                let deltaY = Float(y) + 0.5 - Float(height) / 2
                let distance = (deltaX * deltaX + deltaY * deltaY).squareRoot()
                alpha.append(min(max((radius - distance) / 6 + 0.5, 0), 1))
            }
        }
        let count = width * height
        return SyntheticScene(
            width: width,
            height: height,
            foreground: Array(repeating: brown, count: count),
            background: Array(repeating: grey, count: count),
            alpha: alpha
        )
    }

    /// Straight foreground colors of a refinement, read from `MatteResult.foreground`. The edge tint is off, so
    /// the colors are those of the color estimation alone.
    private static func foregroundColors(scene: SyntheticScene, mask: [Float], estimation: ColorEstimation) async throws -> [SIMD3<Float>] {
        var configuration = MatteConfiguration.photo
        configuration.colorEstimation = estimation
        configuration.edgeTint = 0.0
        configuration.outputsForeground = true
        let result = try await MatteProcessor().refine(
            image: SceneFactory.makeImage(scene.composite, width: scene.width, height: scene.height),
            mask: SceneFactory.makeMask(mask, width: scene.width, height: scene.height),
            configuration: configuration
        )
        let foreground = try #require(result.foreground)
        return Readback.linearPremultipliedPixels(foreground).map { SIMD3($0.x, $0.y, $0.z) }
    }
}
