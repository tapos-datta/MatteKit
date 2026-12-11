import CoreGraphics
import CoreImage
import CoreVideo
import Testing
@testable import MatteKit

@Suite("Segmentation")
struct SegmentationTests {
    @Test func eightBitPixelBufferMask() async throws {
        let buffer = MaskFixtures.makePixelBuffer(width: 8, height: 8, format: kCVPixelFormatType_OneComponent8) { row, width in
            row.initializeMemory(as: UInt8.self, repeating: 128, count: width)
        }
        try await expectAlpha(128, mask: MaskPixelBuffer.makeImage(buffer))
    }

    @Test func floatPixelBufferMask() async throws {
        let buffer = MaskFixtures.makePixelBuffer(width: 8, height: 8, format: kCVPixelFormatType_OneComponent32Float) { row, width in
            row.initializeMemory(as: Float.self, repeating: 0.5, count: width)
        }
        try await expectAlpha(128, mask: MaskPixelBuffer.makeImage(buffer))
        #expect(try MaskPixelBuffer.maximumValue(buffer) == 0.5)
    }

    @Test func unsupportedPixelBufferFormat() {
        let buffer = MaskFixtures.makePixelBuffer(width: 4, height: 4, format: kCVPixelFormatType_64RGBAHalf) { _, _ in }
        #expect(throws: MatteError.unsupportedPixelFormat(kCVPixelFormatType_64RGBAHalf)) {
            try MaskPixelBuffer.makeImage(buffer)
        }
    }

    @Test(.disabled(if: TestEnvironment.isSimulator, TestEnvironment.visionUnavailableReason), arguments: [
        VisionMaskProvider.Target.foregroundSubjects,
        .person(quality: .fast),
        .person(quality: .balanced),
        .person(quality: .accurate),
    ])
    func flatImageHasNoForeground(target: VisionMaskProvider.Target) async throws {
        let image = CIImage(cgImage: SceneFactory.makeCGImage(width: 256, height: 256) { _, _ in (128, 128, 128) })
        let processor = try MatteProcessor()
        await #expect(throws: MatteError.noForegroundFound) {
            try await processor.cutout(image: image, provider: VisionMaskProvider(target: target))
        }
    }

    @Test(.disabled(if: TestEnvironment.isSimulator, TestEnvironment.visionUnavailableReason))
    func foregroundSubjectOnGreenScreen() async throws {
        let width = 512
        let height = 512
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let processor = try MatteProcessor()
        let result = try await processor.cutout(image: SceneFactory.makeImage(scene.composite, width: width, height: height))
        let alpha = MaskFixtures.outputAlpha(result.image)
        let center = alpha[(height / 2) * width + width / 2]
        let corner = alpha[8 * width + 8]
        #expect(center > 0.5 && corner < 0.5, "center \(center), corner \(corner)")
    }

    /// The accurate person level leaves weak values in masks without a person; they must not count as a person.
    @Test(
        .disabled(if: TestEnvironment.isSimulator, TestEnvironment.visionUnavailableReason),
        arguments: [VisionMaskProvider.PersonQuality.fast, .balanced, .accurate]
    )
    func subjectThatIsNotAPersonHasNoPerson(quality: VisionMaskProvider.PersonQuality) async throws {
        let scene = SceneFactory.subjectWithStrands(width: 512, height: 512, background: .greenScreen)
        let processor = try MatteProcessor()
        await #expect(throws: MatteError.noForegroundFound) {
            try await processor.cutout(
                image: SceneFactory.makeImage(scene.composite, width: 512, height: 512),
                provider: VisionMaskProvider(target: .person(quality: quality))
            )
        }
    }

    @Test func customProviderIsUsed() async throws {
        struct HalfMaskProvider: MaskProvider {
            func mask(for image: CIImage) async throws -> CIImage {
                CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 1))
                    .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)))
                    .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 1))
            }
        }
        let image = CIImage(cgImage: SceneFactory.makeCGImage(width: 40, height: 10) { _, _ in (200, 50, 50) })
        let processor = try MatteProcessor()
        let result = try await processor.cutout(image: image, provider: HalfMaskProvider())
        let bytes = Readback.bytes(of: try result.cgImage())
        let rowStart = 5 * 40 * 4
        let leftAlpha = bytes[rowStart + 2 * 4 + 3]
        let rightAlpha = bytes[rowStart + 37 * 4 + 3]
        #expect(leftAlpha == 255)
        #expect(rightAlpha == 0)
    }

    /// `cutout` without a configuration uses the provider's recommended one; a given configuration wins.
    @Test func cutoutUsesRecommendedConfiguration() async throws {
        struct SoftMaskProvider: MaskProvider {
            var recommended: MatteConfiguration?
            func mask(for image: CIImage) async throws -> CIImage {
                CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: image.extent)
            }
            var recommendedConfiguration: MatteConfiguration { recommended ?? .photo }
        }
        let width = 64
        let height = 48
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: width, height: height)
        let processor = try MatteProcessor()
        func pixels(_ result: MatteResult) -> [SIMD4<Float>] { Readback.linearPremultipliedPixels(result.image) }

        var squared = MatteConfiguration.photo
        squared.colorEstimation = .blurFusion
        squared.colorMaskExponent = 2.0
        squared.edge.inwardFeather = .pixels(4)
        let provider = SoftMaskProvider(recommended: squared)
        let mask = try await provider.mask(for: image)

        let implicit = pixels(try await processor.cutout(image: image, provider: provider))
        let explicitRecommended = pixels(try await processor.refine(image: image, mask: mask, configuration: squared))
        let explicitPhoto = pixels(try await processor.cutout(image: image, provider: provider, configuration: .photo))
        let photo = pixels(try await processor.refine(image: image, mask: mask, configuration: .photo))
        #expect(implicit == explicitRecommended)
        #expect(explicitPhoto == photo)
        #expect(implicit != photo)

        let plainProvider = SoftMaskProvider(recommended: nil)
        #expect(pixels(try await processor.cutout(image: image, provider: plainProvider)) == photo)
    }

    @Test func visionRecommendedConfiguration() {
        let foreground = VisionMaskProvider(target: .foregroundSubjects).recommendedConfiguration
        #expect(foreground.colorMaskExponent == 2.0)
        #expect(foreground.edge.inwardFeather == nil)
        #expect(foreground.edgeTint == 1.0)
        let person = VisionMaskProvider(target: .person(quality: .accurate)).recommendedConfiguration
        #expect(person.colorMaskExponent == 2.0)
        #expect(person.edge.inwardFeather == nil)
        #expect(person.edgeTint == 1.0)
    }

    private func expectAlpha(_ expected: Int, mask: CIImage) async throws {
        let image = SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (255, 0, 0) }
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: CIImage(cgImage: image), mask: mask)
        let bytes = Readback.bytes(of: try result.cgImage())
        #expect(abs(Int(bytes[3]) - expected) <= 1, "alpha \(bytes[3])")
    }
}
