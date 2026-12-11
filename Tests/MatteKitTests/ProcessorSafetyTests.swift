import CoreImage
import Foundation
import Metal
import Testing
@testable import MatteKit

/// Memory limits, errors and cancellation of `MatteProcessor`.
@Suite("Processor safety")
struct ProcessorSafetyTests {
    private static let width = 64
    private static let height = 48

    private static func input() -> (image: CIImage, mask: CIImage) {
        let scene = SceneFactory.subjectWithStrands(width: width, height: height, background: .greenScreen)
        return (SceneFactory.makeImage(scene.composite, width: width, height: height),
                SceneFactory.makeMask(scene.alpha, width: width, height: height))
    }

    /// Concurrent calls wait for each other, so their textures never add up.
    @Test func refinementsRunOneAtATime() async throws {
        let processor = try MatteProcessor()
        let (image, mask) = Self.input()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask { _ = try await processor.refine(image: image, mask: mask) }
            }
            try await group.waitForAll()
        }
        #expect(await processor.peakConcurrentRefinements == 1)
    }

    @Test func tooLittleMemoryThrowsBeforeGPUWork() async throws {
        let processor = try MatteProcessor()
        await processor.setAvailableMemory { 1_000 }
        let (image, mask) = Self.input()
        let required = MemoryEstimate.bytes(width: Self.width, height: Self.height, configuration: .photo)
        await #expect(throws: MatteError.insufficientMemory(required: required, available: 1_000)) {
            _ = try await processor.refine(image: image, mask: mask)
        }
        #expect(await processor.textureAllocationCount == 0)
        await processor.setAvailableMemory { nil }
        _ = try await processor.refine(image: image, mask: mask)
    }

    /// A second refinement of the same size reuses the pooled textures, which the system already counts as
    /// used: they must count as free for it, or a run that fit once would fail the next time.
    @Test func pooledTexturesCountAsAvailable() async throws {
        let processor = try MatteProcessor()
        let (image, mask) = Self.input()
        _ = try await processor.refine(image: image, mask: mask)
        let required = MemoryEstimate.bytes(width: Self.width, height: Self.height, configuration: .photo)
        let reusable = await processor.reusableTextureBytes(width: Self.width, height: Self.height)
        #expect(reusable > 0)
        await processor.setAvailableMemory { required - reusable }
        _ = try await processor.refine(image: image, mask: mask)
        await processor.setAvailableMemory { required - reusable - 1 }
        await #expect(throws: MatteError.insufficientMemory(required: required, available: required - 1)) {
            _ = try await processor.refine(image: image, mask: mask)
        }
    }

    @Test func memoryEstimateFollowsTheSettings() {
        func bytes(_ change: (inout MatteConfiguration) -> Void) -> Int {
            var configuration = MatteConfiguration.photo
            change(&configuration)
            return MemoryEstimate.bytes(width: 1000, height: 1000, configuration: configuration)
        }
        let base = bytes { _ in }
        #expect(base == 1_000_000 * (MemoryEstimate.consistentBytesPerPixel + MemoryEstimate.edgeTintBytesPerPixel))
        #expect(bytes { $0.edgeTint = 0 } < base)
        #expect(bytes { $0.colorEstimation = .blurFusion } > base)
        #expect(bytes { $0.outputsForeground = true } > base)
        #expect(bytes { $0.maskRefinement = .guidedFilter() } > base)
    }

    @Test func everyErrorHasADescription() {
        let errors: [MatteError] = [
            .metalUnavailable, .shaderLibraryFailed("x"), .commandBufferFailed("x"), .gpuNotPermitted,
            .insufficientMemory(required: 4_700_000_000, available: 2_000_000_000),
            .insufficientMemory(required: 1_000, available: nil), .invalidImage, .invalidMask,
            .outputCreationFailed, .noForegroundFound, .segmentationFailed("x"),
            .unsupportedPixelFormat(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
        ]
        for error in errors {
            let text = error.localizedDescription
            #expect(!text.isEmpty && !text.contains("MatteKit.MatteError"), "\(error): \(text)")
        }
        #expect(MatteError.unsupportedPixelFormat(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange).localizedDescription.contains("'420f'"))
        #expect(MatteError.insufficientMemory(required: 4_700_000_000, available: 2_000_000_000).localizedDescription.contains("GB"))
    }

    @Test func commandBufferErrorsMapToActionableCases() {
        func error(_ code: MTLCommandBufferError.Code) -> NSError {
            NSError(domain: MTLCommandBufferErrorDomain, code: Int(code.rawValue))
        }
        #expect(MatteProcessor.matteError(for: error(.notPermitted), required: 10) == .gpuNotPermitted)
        #expect(MatteProcessor.matteError(for: error(.outOfMemory), required: 10) == .insufficientMemory(required: 10, available: nil))
        if case .commandBufferFailed = MatteProcessor.matteError(for: error(.timeout), required: 10) {} else {
            Issue.record("a timeout must stay commandBufferFailed")
        }
    }

    @Test func cancelledRefinementThrowsCancellationError() async throws {
        let processor = try MatteProcessor()
        let (image, mask) = Self.input()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await processor.refine(image: image, mask: mask)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}
