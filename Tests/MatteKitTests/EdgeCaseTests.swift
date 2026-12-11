import CoreGraphics
import CoreImage
import Testing
@testable import MatteKit

@Suite("Edge cases")
struct EdgeCaseTests {
    @Test(arguments: [(400, 200), (1, 64), (64, 1), (16, 16)])
    func keepsSizeAndProducesFinitePixels(width: Int, height: Int) async throws {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height)
        )
        #expect(result.image.extent == CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = Readback.linearPremultipliedPixels(result.image)
        #expect(pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
    }

    @Test func blackMaskGivesTransparentOutput() async throws {
        let width = 48
        let height = 32
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask([Float](repeating: 0, count: width * height), width: width, height: height)
        )
        let pixels = Readback.linearPremultipliedPixels(result.image)
        #expect(pixels.allSatisfy { $0.x.isFinite && abs($0.w) < 1e-3 && abs($0.x) < 1e-3 })
    }

    /// With alpha 1 everywhere the update reduces to `F' = I`, so the image must pass through unchanged.
    @Test func whiteMaskKeepsImage() async throws {
        let width = 48
        let height = 32
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .smoothTexture)
        let composite = scene.composite
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(composite, width: width, height: height),
            mask: SceneFactory.makeMask([Float](repeating: 1, count: width * height), width: width, height: height)
        )
        let pixels = Readback.linearPremultipliedPixels(result.image)
        var maximumDifference: Float = 0
        for (pixel, color) in zip(pixels, composite) {
            maximumDifference = max(maximumDifference, maximumAbsoluteDifference(SIMD3(pixel.x, pixel.y, pixel.z), color), abs(pixel.w - 1))
        }
        #expect(maximumDifference < 0.005, "maximum difference \(maximumDifference)")
    }

    @Test func smallMaskIsScaledToImage() async throws {
        let image = SceneFactory.makeCGImage(width: 120, height: 80) { _, _ in (128, 128, 128) }
        let mask = SceneFactory.makeGrayMask(width: 30, height: 20) { x, _ in x < 15 ? 0 : 255 }
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: image, mask: mask)
        let output = try result.cgImage()
        #expect(output.width == 120 && output.height == 80)
        let bytes = Readback.bytes(of: output)
        let row = 40 * 120 * 4
        #expect(bytes[row + 10 * 4 + 3] == 0)
        #expect(bytes[row + 110 * 4 + 3] == 255)
    }

    @Test func colorMaskUsesRedChannel() async throws {
        let image = SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (200, 100, 50) }
        let redMask = SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (255, 0, 0) }
        let cyanMask = SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (0, 255, 255) }
        let processor = try MatteProcessor()
        let redBytes = Readback.bytes(of: try await processor.refine(image: image, mask: redMask).cgImage())
        let cyanBytes = Readback.bytes(of: try await processor.refine(image: image, mask: cyanMask).cgImage())
        #expect(redBytes[3] == 255)
        #expect(cyanBytes[3] == 0)
    }

    @Test func outputIsNotFlipped() async throws {
        let image = SceneFactory.makeCGImage(width: 4, height: 8) { _, y in y < 4 ? (255, 0, 0) : (0, 0, 255) }
        let mask = SceneFactory.makeGrayMask(width: 4, height: 8) { _, _ in 255 }
        let processor = try MatteProcessor()
        let bytes = Readback.bytes(of: try await processor.refine(image: image, mask: mask).cgImage())
        #expect(Array(bytes[0..<3]) == [255, 0, 0], "top row \(Array(bytes[0..<4]))")
        let bottom = 7 * 4 * 4
        #expect(Array(bytes[bottom..<(bottom + 3)]) == [0, 0, 255])
    }

    @Test func straightAndPremultipliedAlpha() async throws {
        let image = SceneFactory.makeCGImage(width: 4, height: 4) { _, _ in (255, 0, 0) }
        let mask = SceneFactory.makeGrayMask(width: 4, height: 4) { _, _ in 128 }
        let processor = try MatteProcessor()

        let straight = Readback.bytes(of: try await processor.refine(image: image, mask: mask).cgImage())
        var configuration = MatteConfiguration.photo
        configuration.alphaFormat = .premultiplied
        let premultiplied = Readback.bytes(
            of: try await processor.refine(image: image, mask: mask, configuration: configuration).cgImage()
        )
        #expect(isClose(Array(straight[0..<4]), [255, 0, 0, 128]), "straight \(Array(straight[0..<4]))")
        #expect(isClose(Array(premultiplied[0..<4]), [128, 0, 0, 128]), "premultiplied \(Array(premultiplied[0..<4]))")
    }

    @Test func displayP3IsKept() async throws {
        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let image = SceneFactory.makeCGImage(width: 8, height: 8, colorSpace: displayP3) { _, _ in (255, 0, 0) }
        let mask = SceneFactory.makeGrayMask(width: 8, height: 8) { _, _ in 255 }
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: image, mask: mask)
        let output = try result.cgImage()
        #expect(output.colorSpace?.name == CGColorSpace.displayP3)
        let bytes = Readback.bytes(of: output)
        #expect(isClose(Array(bytes[0..<4]), [255, 0, 0, 255]), "pixel \(Array(bytes[0..<4]))")
    }

    @Test func keepsNonZeroOrigin() async throws {
        let scene = SceneFactory.subjectWithStrands(width: 64, height: 64, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: 64, height: 64)
            .cropped(to: CGRect(x: 10, y: 20, width: 40, height: 30))
        let mask = SceneFactory.makeMask(scene.alpha, width: 64, height: 64)
            .cropped(to: CGRect(x: 10, y: 20, width: 40, height: 30))
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: image, mask: mask)
        #expect(result.image.extent == CGRect(x: 10, y: 20, width: 40, height: 30))
        #expect(result.mask.extent == CGRect(x: 10, y: 20, width: 40, height: 30))
    }

    @Test func infiniteMaskIsCropped() async throws {
        let image = SceneFactory.makeCGImage(width: 16, height: 16) { _, _ in (10, 200, 30) }
        let processor = try MatteProcessor()
        let result = try await processor.refine(image: CIImage(cgImage: image), mask: CIImage(color: .white))
        let bytes = Readback.bytes(of: try result.cgImage())
        #expect(isClose(Array(bytes[0..<4]), [10, 200, 30, 255]), "pixel \(Array(bytes[0..<4]))")
    }

    @Test func rejectsInvalidInput() async throws {
        let processor = try MatteProcessor()
        let image = CIImage(cgImage: SceneFactory.makeCGImage(width: 8, height: 8) { _, _ in (0, 0, 0) })
        await #expect(throws: MatteError.invalidImage) {
            try await processor.refine(image: CIImage(color: .red), mask: image)
        }
        await #expect(throws: MatteError.invalidMask) {
            try await processor.refine(image: image, mask: CIImage.empty())
        }
    }

    @Test func reusesPooledTextures() async throws {
        let scene = SceneFactory.subjectWithStrands(width: 96, height: 64, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: 96, height: 64)
        let mask = SceneFactory.makeMask(scene.alpha, width: 96, height: 64)
        let processor = try MatteProcessor()
        _ = try await processor.refine(image: image, mask: mask)
        let countAfterFirst = await processor.textureAllocationCount
        for _ in 0..<3 {
            _ = try await processor.refine(image: image, mask: mask)
        }
        #expect(await processor.textureAllocationCount == countAfterFirst)
    }

    @Test func releasesPooledTexturesOfOtherSizes() async throws {
        let scene = SceneFactory.subjectWithStrands(width: 96, height: 64, background: .greenScreen)
        let image = SceneFactory.makeImage(scene.composite, width: 96, height: 64)
        let mask = SceneFactory.makeMask(scene.alpha, width: 96, height: 64)
        let processor = try MatteProcessor()
        var halfScale = MatteConfiguration.photo
        halfScale.colorEstimation = .blurFusion
        halfScale.largePassScale = 0.5

        _ = try await processor.refine(image: image, mask: mask)
        let fullScaleBytes = await processor.pooledTextureBytes
        _ = try await processor.refine(image: image, mask: mask, configuration: halfScale)
        _ = try await processor.refine(image: image, mask: mask)
        // The half-scale textures are gone; only one refinement's textures wait in the pool.
        #expect(await processor.pooledTextureBytes == fullScaleBytes)
    }

    /// The export renders in bands of rows. An image taller than one band must match one render of the
    /// whole image, row for row.
    @Test func bandedExportMatchesSingleRender() async throws {
        let width = 48
        let height = ColorPipeline.exportBandRows * 2 + 88
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        var configuration = MatteConfiguration.photo
        configuration.alphaFormat = .premultiplied
        let result = try await MatteProcessor().refine(
            image: SceneFactory.makeImage(scene.composite, width: width, height: height),
            mask: SceneFactory.makeMask(scene.alpha, width: width, height: height),
            configuration: configuration
        )

        let cgImage = try result.cgImage()
        let exported = try #require(cgImage.dataProvider?.data as Data?)
        #expect(cgImage.bytesPerRow == width * 4)

        var reference = [Float](repeating: 0, count: width * height * 4)
        reference.withUnsafeMutableBytes { buffer in
            CIContext().render(
                result.image,
                toBitmap: buffer.baseAddress!,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: result.image.extent,
                format: .RGBAf,
                colorSpace: result.colorSpace
            )
        }
        let expected = reference.map { UInt8((min(max($0, 0.0), 1.0) * 255.0).rounded()) }
        let mismatchedBytes = zip(exported, expected).filter { abs(Int($0) - Int($1)) > 1 }.count
        #expect(exported.count == expected.count)
        #expect(mismatchedBytes == 0)
    }

    @Test func pngDataIsValid() async throws {
        let scene = SceneFactory.subjectWithStrands(width: 32, height: 32, background: .greenScreen)
        let processor = try MatteProcessor()
        let result = try await processor.refine(
            image: SceneFactory.makeImage(scene.composite, width: 32, height: 32),
            mask: SceneFactory.makeMask(scene.alpha, width: 32, height: 32)
        )
        let data = try result.pngData()
        #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    private func isClose(_ actual: [UInt8], _ expected: [UInt8], tolerance: Int = 1) -> Bool {
        zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
    }
}
