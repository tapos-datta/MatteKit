import CoreImage
import Testing
@testable import MatteKit

@Suite("Edge tint")
struct EdgeTintTests {
    /// The GPU tint matches the CPU reference, given the same colors from the color estimation.
    @Test(arguments: [(64, 48, BackgroundKind.greenScreen, Float(0.5)), (200, 120, .smoothTexture, 1.0), (200, 120, .greenScreen, 0.5)])
    func matchesCPUReference(width: Int, height: Int, background: BackgroundKind, strength: Float) async throws {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: background)
        let estimated = try await Self.foregroundColors(scene: scene, mask: scene.alpha, edgeTint: 0.0)
        let tinted = try await Self.foregroundColors(scene: scene, mask: scene.alpha, edgeTint: strength)
        let reference = EdgeTintReference.tint(
            colors: estimated,
            color: scene.composite,
            alpha: scene.alpha,
            width: width,
            height: height,
            strength: strength,
            band: MatteConfiguration.edgeTintBand(shortSide: min(width, height))
        )
        var maximumDifference: Float = 0
        var changed = 0
        for index in reference.indices {
            maximumDifference = max(maximumDifference, maximumAbsoluteDifference(tinted[index], reference[index]))
            if maximumAbsoluteDifference(tinted[index], estimated[index]) > 0.01 {
                changed += 1
            }
        }
        #expect(changed > 0, "the tint must change some edge pixels")
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
    }

    /// An orange disk on saturated green, cut with a mask 2 px too wide. The color estimation keeps green in
    /// the blends that the mask calls opaque; the tint removes most of it.
    @Test func tooWideMaskLosesGreenFringe() async throws {
        let scene = Self.disk(subject: SIMD3(0.8, 0.35, 0.1), background: SIMD3(0.05, 0.6, 0.1), width: 160, height: 120)
        let wideMask = MorphologyReference.extreme(scene.alpha, width: scene.width, height: scene.height, radius: 2, useMinimum: false)
        let visibleBlend = scene.alpha.indices.filter { wideMask[$0] > 0.05 && scene.alpha[$0] > 0.05 && scene.alpha[$0] < 0.95 }
        #expect(visibleBlend.count > 100)

        func meanGreenExcess(_ edgeTint: Float) async throws -> Float {
            let colors = try await Self.foregroundColors(scene: scene, mask: wideMask, edgeTint: edgeTint)
            let total = visibleBlend.reduce(Float(0)) { sum, index in
                let pixel = colors[index]
                return sum + wideMask[index] * max(pixel.y - pixel.x, 0)
            }
            return total / Float(visibleBlend.count)
        }
        let untinted = try await meanGreenExcess(0.0)
        let tinted = try await meanGreenExcess(0.5)
        let full = try await meanGreenExcess(1.0)
        #expect(untinted > 0.015, "the scene must keep green without the tint; it kept \(untinted)")
        #expect(tinted < 0.6 * untinted, "half strength \(tinted), off \(untinted)")
        #expect(full < 0.2 * untinted, "full strength \(full), off \(untinted)")
    }

    /// A dark disk on white with a mask 2 px too wide. The blends are bright from the white; the tint must not
    /// carry that brightness into the subject hue.
    @Test func lightBackgroundDoesNotBrightenDarkEdge() async throws {
        let subject = SIMD3<Float>(0.08, 0.04, 0.02)
        let scene = Self.disk(subject: subject, background: SIMD3(0.9, 0.9, 0.9), width: 160, height: 120)
        let wideMask = MorphologyReference.extreme(scene.alpha, width: scene.width, height: scene.height, radius: 2, useMinimum: false)
        let colors = try await Self.foregroundColors(scene: scene, mask: wideMask, edgeTint: 1.0)
        let subjectLuminance = (subject * EdgeTintReference.luminance).sum()
        let band = scene.alpha.indices.filter { wideMask[$0] > 0.5 && scene.alpha[$0] < 0.95 }
        #expect(band.count > 100)
        let brightest = band.map { (colors[$0] * EdgeTintReference.luminance).sum() }.max() ?? 0
        #expect(brightest < subjectLuminance + 0.02, "brightest edge \(brightest), subject \(subjectLuminance)")
    }

    /// Dark cloth between a bright wall and skin, where the mask is unsure. The cloth is no mix of skin and
    /// wall, so even the full tint keeps it dark instead of painting it in the skin color.
    @Test func darkSubjectNextToCoreKeepsItsColor() async throws {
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
        let colors = try await Self.foregroundColors(scene: scene, mask: mask, edgeTint: 1.0)
        let largest = unsureCloth.map { maximumAbsoluteDifference(colors[$0], cloth) }.max() ?? 1
        #expect(largest < 0.02, "largest cloth change \(largest)")
    }

    @Test func settingsResolve() {
        #expect(MatteConfiguration().edgeTint == 0.5)
        #expect(MatteConfiguration.video.edgeTint == 0.5)
        var configuration = MatteConfiguration(edgeTint: 3.0)
        #expect(configuration.resolvedEdgeTint == 1.0)
        configuration.edgeTint = -1.0
        #expect(configuration.resolvedEdgeTint == 0.0)
        configuration.edgeTint = .nan
        #expect(configuration.resolvedEdgeTint == 0.0)
        #expect(MatteConfiguration.edgeTintBand(shortSide: 1080) == 4)
        #expect(MatteConfiguration.edgeTintBand(shortSide: 3024) == 11)
        #expect(MatteConfiguration.edgeTintBand(shortSide: 100) == 2)
        #expect(MatteConfiguration.edgeTintBand(shortSide: 20_000) == 16)
    }

    // MARK: - Helpers

    /// Flat disk with a soft 3 px edge over a flat background, linear colors.
    private static func disk(subject: SIMD3<Float>, background: SIMD3<Float>, width: Int, height: Int) -> SyntheticScene {
        let radius = Float(min(width, height)) * 0.3
        var alpha = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                let deltaX = Float(x) + 0.5 - Float(width) / 2
                let deltaY = Float(y) + 0.5 - Float(height) / 2
                let distance = (deltaX * deltaX + deltaY * deltaY).squareRoot()
                alpha.append(min(max((radius - distance) / 3 + 0.5, 0), 1))
            }
        }
        let count = width * height
        return SyntheticScene(
            width: width,
            height: height,
            foreground: Array(repeating: subject, count: count),
            background: Array(repeating: background, count: count),
            alpha: alpha
        )
    }

    /// Straight foreground colors of a default refinement with the given tint.
    private static func foregroundColors(scene: SyntheticScene, mask: [Float], edgeTint: Float) async throws -> [SIMD3<Float>] {
        var configuration = MatteConfiguration.photo
        configuration.edgeTint = edgeTint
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
