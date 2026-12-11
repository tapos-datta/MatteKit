import CoreGraphics
import CoreImage
import Testing
@testable import MatteKit

@Suite("Mask preparation")
struct MaskPreparationTests {
    // MARK: - Guided filter

    /// The GPU guided filter matches the CPU reference, borders included.
    @Test(arguments: [(64, 48, 3), (200, 120, 6)])
    func guidedFilterMatchesCPUReference(width: Int, height: Int, radius: Int) async throws {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let composite = scene.composite
        let rough = MaskFixtures.degraded(scene.alpha, width: width, height: height, factor: 4)
        var configuration = MatteConfiguration.photo
        configuration.maskRefinement = .guidedFilter(radius: radius, epsilon: 0.0001)

        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(composite, width: width, height: height),
            mask: SceneFactory.makeMask(rough, width: width, height: height),
            configuration: configuration
        )
        let gpu = MaskFixtures.outputAlpha(result.image)
        let reference = GuidedFilterReference.filter(
            color: composite.map(MaskFixtures.halfRounded),
            mask: rough.map(MaskFixtures.halfRounded),
            width: width,
            height: height,
            radius: radius,
            epsilon: 0.0001
        )
        let maximumDifference = zip(gpu, reference).map { abs($0 - $1) }.max() ?? 0
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
    }

    /// The guided filter moves a low-resolution mask toward the true alpha.
    @Test(arguments: [BackgroundKind.greenScreen, .smoothTexture])
    func guidedFilterImprovesLowResolutionMask(background: BackgroundKind) async throws {
        let width = 256
        let height = 256
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: background)
        let rough = MaskFixtures.degraded(scene.alpha, width: width, height: height, factor: 8)
        var configuration = MatteConfiguration.photo
        configuration.maskRefinement = .guidedFilter()

        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(rough, width: width, height: height),
            configuration: configuration
        )
        let refinedError = MaskFixtures.bandError(MaskFixtures.outputAlpha(result.image), truth: scene.alpha)
        let roughError = MaskFixtures.bandError(rough, truth: scene.alpha)
        print("guided filter, \(background): refined \(refinedError), rough \(roughError)")
        #expect(refinedError < 0.8 * roughError, "refined \(refinedError), rough \(roughError)")
    }

    /// Images with a short side above 1080 px run the guided filter at reduced resolution.
    @Test func guidedFilterPlanReducesLargeImages() {
        let large = GuidedFilterPlan(radius: nil, epsilon: 0.001, width: 4032, height: 3024)
        #expect(large.guideHeight == 1080)
        #expect(large.guideWidth == 1440)
        #expect((32...33).contains(large.guideRadius))
        let small = GuidedFilterPlan(radius: 5, epsilon: 0, width: 640, height: 480)
        #expect(small.guideWidth == 640 && small.guideRadius == 5 && small.epsilon == MatteConfiguration.guidedFilterMinimumEpsilon)
    }

    @Test func guidedFilterRunsAtReducedResolution() async throws {
        let width = 1600
        let height = 1200
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        var configuration = MatteConfiguration.photo
        configuration.maskRefinement = .guidedFilter()
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(MaskFixtures.degraded(scene.alpha, width: width, height: height, factor: 8), width: width, height: height),
            configuration: configuration
        )
        let alpha = MaskFixtures.outputAlpha(result.image)
        #expect(alpha.allSatisfy { $0.isFinite })
        #expect(alpha[(height / 2) * width + width / 2] > 0.95)
        #expect(alpha[10 * width + 10] < 0.05)
    }

    // MARK: - Edge shift and feather

    @Test(arguments: [Float(-2.0), -0.5, 0.5, 2.0, -1.0])
    func edgeShiftMatchesCPUReference(shift: Float) async throws {
        let width = 64
        let height = 48
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        var configuration = MatteConfiguration.photo
        configuration.edge = EdgeAdjustment(shift: shift)
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )
        let gpu = MaskFixtures.outputAlpha(result.image)
        let reference = MorphologyReference.shift(scene.alpha.map(MaskFixtures.halfRounded), width: width, height: height, shift: shift)
        let maximumDifference = zip(gpu, reference).map { abs($0 - $1) }.max() ?? 0
        #expect(maximumDifference < 0.005, "maximum difference \(maximumDifference)")
    }

    @Test func edgeShiftChangesAreaMonotonically() async throws {
        let width = 96
        let height = 96
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: width, height: height)
        let mask = SceneFactory.makeMask(scene.alpha, width: width, height: height)
        let processor = try MatteProcessor()
        var areas: [Float] = []
        for shift: Float in [-2.0, -0.5, 0.0, 0.5, 2.0] {
            var configuration = MatteConfiguration.photo
            configuration.edge = EdgeAdjustment(shift: shift)
            let result = try await processor.refine(image: image, mask: mask, configuration: configuration)
            areas.append(MaskFixtures.outputAlpha(result.image).reduce(0, +))
        }
        #expect(zip(areas, areas.dropFirst()).allSatisfy { $0 < $1 }, "areas \(areas)")
    }

    @Test func featherWidensTransitionBand() async throws {
        let width = 96
        let height = 96
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: width, height: height)
        let mask = SceneFactory.makeMask(scene.alpha, width: width, height: height)
        let processor = try MatteProcessor()

        func bandCount(feather: Float) async throws -> Int {
            var configuration = MatteConfiguration.photo
            configuration.edge = EdgeAdjustment(feather: feather)
            let result = try await processor.refine(image: image, mask: mask, configuration: configuration)
            return MaskFixtures.outputAlpha(result.image).filter { $0 > 0.05 && $0 < 0.95 }.count
        }
        let sharp = try await bandCount(feather: 0)
        let soft = try await bandCount(feather: 1)
        #expect(soft > sharp, "band \(sharp) -> \(soft)")
    }

    // MARK: - Inward feather

    /// A hard-edged disc, like a thresholded mask or one from a drawing tool.
    private func hardDisc(width: Int, height: Int) -> [Float] {
        (0..<(width * height)).map { index in
            let x = Float(index % width) - Float(width) * 0.5
            let y = Float(index / width) - Float(height) * 0.5
            return (x * x + y * y).squareRoot() < Float(min(width, height)) * 0.3 ? 1 : 0
        }
    }

    /// The same disc with a 3 px ramp, like the upscaled masks from segmentation. Values are stored in half
    /// precision, as the mask texture holds them.
    private func gradedDisc(width: Int, height: Int) -> [Float] {
        (0..<(width * height)).map { index in
            let x = Float(index % width) + 0.5 - Float(width) * 0.5
            let y = Float(index / width) + 0.5 - Float(height) * 0.5
            let distance = (x * x + y * y).squareRoot()
            return MaskFixtures.halfRounded(min(max((Float(min(width, height)) * 0.3 - distance) / 3 + 0.5, 0), 1))
        }
    }

    /// The GPU inward feather matches the CPU reference, borders included. It gives the mask for colors.
    @Test(arguments: [Float(4.0), 10.0])
    func inwardFeatherMatchesCPUReference(featherWidth: Float) throws {
        let width = 160
        let height = 120
        let mask = gradedDisc(width: width, height: height)
        var configuration = MatteConfiguration.photo
        configuration.edge.inwardFeather = .pixels(featherWidth)
        let gpu = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: configuration).colors
        let reference = InwardFeatherReference.feather(mask, width: width, height: height, featherWidth: featherWidth)
        let maximumDifference = zip(gpu, reference).map { abs($0 - $1) }.max() ?? 0
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
    }

    /// The fade stays inside: no pixel rises above the antialiased input, the center stays opaque and pixels
    /// beyond the antialias ramp stay clear.
    @Test func inwardFeatherNeverGrowsTheMask() throws {
        let width = 160
        let height = 120
        let mask = gradedDisc(width: width, height: height)
        var configuration = MatteConfiguration.photo
        configuration.edge.inwardFeather = .pixels(12)
        let output = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: configuration).colors
        let antialiased = InwardFeatherReference.gaussian(mask, width: width, height: height, sigma: 0.8)
        let excess = zip(output, antialiased).map { $0 - $1 }.max() ?? 0
        #expect(excess < 0.004, "excess \(excess)")
        #expect(output[(height / 2) * width + width / 2] > 0.995)
        let outside = output.indices.filter { index in
            let x = Float(index % width) - Float(width) * 0.5
            let y = Float(index / width) - Float(height) * 0.5
            return (x * x + y * y).squareRoot() > Float(min(width, height)) * 0.3 + 4
        }
        #expect(outside.allSatisfy { output[$0] < 0.002 })
        // It also fades: some former opaque pixels near the edge are now semi-transparent.
        let faded = mask.indices.filter { mask[$0] == 1 && output[$0] < 0.9 }.count
        #expect(faded > 0)
    }

    /// The inward feather changes only the mask for colors: the cutout keeps the input mask as alpha.
    @Test func inwardFeatherKeepsOutputAlpha() async throws {
        let width = 160
        let height = 120
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let mask = gradedDisc(width: width, height: height)
        var configuration = MatteConfiguration.photo
        configuration.edge.inwardFeather = .automatic
        let result = try await MatteProcessor().refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(mask, width: width, height: height),
            configuration: configuration
        )
        let difference = zip(MaskFixtures.outputAlpha(result.image), mask).map { abs($0 - $1) }.max() ?? 1
        #expect(difference < 0.002, "largest alpha change \(difference)")
        let prepared = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: configuration)
        #expect(prepared.alpha == mask)
        #expect(prepared.colors != mask, "the color mask must still be feathered")
    }

    // MARK: - Hard-step antialias

    /// A hard 0/1 mask gets a 0.8 px antialias at its steps, in the output alpha and in the mask for colors.
    @Test func hardMaskIsAntialiased() throws {
        let width = 160
        let height = 120
        let mask = hardDisc(width: width, height: height)
        let prepared = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: .photo)
        let smoothed = InwardFeatherReference.gaussian(mask, width: width, height: height, sigma: 0.8)
        let minimum = MorphologyReference.extreme(mask, width: width, height: height, radius: 2, useMinimum: true)
        let maximum = MorphologyReference.extreme(mask, width: width, height: height, radius: 2, useMinimum: false)
        let reference = mask.indices.map { index in
            let step = ConsistentColorsReference.smoothstep(0.6, 0.9, maximum[index] - minimum[index])
            return mask[index] + (smoothed[index] - mask[index]) * step
        }
        let maximumDifference = zip(prepared.alpha, reference).map { abs($0 - $1) }.max() ?? 1
        #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
        #expect(prepared.alpha.contains { $0 > 0.1 && $0 < 0.9 }, "the steps must become graded")
        #expect(prepared.colors == prepared.alpha)
    }

    /// A graded mask with thin opaque strands, as a precise matte has, stays exactly as given: a step test per
    /// pixel alone would blur the strands.
    @Test func gradedMaskWithStrandsIsUnchanged() throws {
        let width = 200
        let height = 120
        let mask = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen).alpha
            .map { MaskFixtures.halfRounded(min(max($0, 0), 1)) }
        let prepared = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: .photo)
        let maximumDifference = zip(prepared.alpha, mask).map { abs($0 - $1) }.max() ?? 1
        #expect(maximumDifference < 0.001, "maximum difference \(maximumDifference)")
    }

    /// A disc with a 1 px antialiased edge, as drawing tools make it, is graded: it stays as given.
    @Test func onePixelAntialiasedMaskIsUnchanged() throws {
        let width = 256
        let height = 256
        let mask = (0..<(width * height)).map { index -> Float in
            let x = Float(index % width) + 0.5 - 128
            let y = Float(index / width) + 0.5 - 128
            return MaskFixtures.halfRounded(min(max(0.5 - ((x * x + y * y).squareRoot() - 80), 0), 1))
        }
        let prepared = try MaskPreparationHarness.prepare(mask: mask, width: width, height: height, configuration: .photo)
        let maximumDifference = zip(prepared.alpha, mask).map { abs($0 - $1) }.max() ?? 1
        #expect(maximumDifference < 0.002, "maximum difference \(maximumDifference)")
    }

    @Test func inwardFeatherWidth() {
        func width(_ feather: FeatherWidth?, longSide: Int) -> Float {
            MatteConfiguration(edge: EdgeAdjustment(inwardFeather: feather)).resolvedInwardFeatherWidth(longSide: longSide)
        }
        #expect(width(nil, longSide: 4000) == 0)
        #expect(width(.automatic, longSide: 100) == 2)
        #expect(width(.automatic, longSide: 1620) == 8)
        #expect(width(.automatic, longSide: 10_000) == 24)
        #expect(width(.pixels(6), longSide: 10) == 6)
        #expect(width(.pixels(40), longSide: 10) == 32)
        #expect(width(.pixels(-1), longSide: 10) == 0)
        #expect(width(.pixels(.nan), longSide: 10) == 0)
    }

    // MARK: - Outputs

    @Test func foregroundOutput() async throws {
        let width = 64
        let height = 48
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: width, height: height)
        let mask = SceneFactory.makeMask(scene.alpha, width: width, height: height)
        let processor = try MatteProcessor()

        let plain = try await processor.refine(image: image, mask: mask)
        #expect(plain.foreground == nil)

        var configuration = MatteConfiguration.photo
        configuration.outputsForeground = true
        let result = try await processor.refine(image: image, mask: mask, configuration: configuration)
        let foreground = Readback.linearPremultipliedPixels(try #require(result.foreground))
        let cutout = Readback.linearPremultipliedPixels(result.image)
        var maximumDifference: Float = 0
        for (color, premultiplied) in zip(foreground, cutout) {
            #expect(abs(color.w - 1) < 1e-3)
            let recomposed = SIMD3(color.x, color.y, color.z) * premultiplied.w
            maximumDifference = max(maximumDifference, maximumAbsoluteDifference(recomposed, SIMD3(premultiplied.x, premultiplied.y, premultiplied.z)))
        }
        #expect(maximumDifference < 0.005, "maximum difference \(maximumDifference)")
    }

    /// `result.mask` follows the input convention: rendered in sRGB, it gives the stored mask values.
    @Test func maskOutputKeepsStoredValues() async throws {
        let image = SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (90, 160, 40) }
        let mask = SceneFactory.makeGrayMask(width: 8, height: 8) { x, _ in x < 4 ? 128 : 255 }
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: image, mask: mask)
        #expect(result.mask.extent == CGRect(x: 0, y: 0, width: 8, height: 8))

        var bytes = [UInt8](repeating: 0, count: 8 * 8 * 4)
        Readback.context.render(
            result.mask,
            toBitmap: &bytes,
            rowBytes: 8 * 4,
            bounds: result.mask.extent,
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        #expect(abs(Int(bytes[0]) - 128) <= 1, "left \(bytes[0])")
        #expect(bytes[7 * 4] >= 254, "right \(bytes[7 * 4])")
    }
}
