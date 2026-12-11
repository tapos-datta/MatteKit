import CoreGraphics
import CoreImage
import CoreVideo
import IOSurface
import Testing
@testable import MatteKit

@Suite("Video session")
struct VideoSessionTests {
    private static let width = 96
    private static let height = 64

    /// A frame with a bright subject disc on a green background, so Blur-Fusion has edge colors to clean.
    private static func makeFrame(width: Int = width, height: Int = height) -> CVPixelBuffer {
        MaskFixtures.makePixelBuffer(width: width, height: height, format: kCVPixelFormatType_32BGRA) { row, rowWidth in
            let bytes = row.assumingMemoryBound(to: UInt8.self)
            for x in 0..<rowWidth {
                bytes[x * 4 + 0] = UInt8((x * 7) % 256)   // blue
                bytes[x * 4 + 1] = 200                    // green
                bytes[x * 4 + 2] = UInt8((x * 3) % 256)   // red
                bytes[x * 4 + 3] = 255
            }
        }
    }

    /// A one-channel 8-bit mask, first value top-left.
    private static func makeMask(_ values: [Float], width: Int = width, height: Int = height) -> CVPixelBuffer {
        var rowIndex = 0
        return MaskFixtures.makePixelBuffer(width: width, height: height, format: kCVPixelFormatType_OneComponent8) { row, rowWidth in
            let bytes = row.assumingMemoryBound(to: UInt8.self)
            for x in 0..<rowWidth {
                bytes[x] = UInt8((min(max(values[rowIndex * rowWidth + x], 0), 1) * 255).rounded())
            }
            rowIndex += 1
        }
    }

    private static func disc(radius: Double, width: Int = width, height: Int = height) -> [Float] {
        (0..<(width * height)).map { index in
            let dx = Double(index % width) - Double(width) / 2
            let dy = Double(index / width) - Double(height) / 2
            return Float(min(max(radius - (dx * dx + dy * dy).squareRoot(), 0), 1))
        }
    }

    /// BGRA bytes of a pixel buffer, without row padding.
    private static func bytes(of pixelBuffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        return (0..<height).flatMap { y in Array(UnsafeBufferPointer(start: base + y * bytesPerRow, count: width * 4)) }
    }

    private static func alpha(of pixelBuffer: CVPixelBuffer) -> [Float] {
        let pixels = bytes(of: pixelBuffer)
        return stride(from: 3, to: pixels.count, by: 4).map { Float(pixels[$0]) / 255 }
    }

    @Test func videoConfigurationValues() {
        let video = MatteConfiguration.video
        #expect(video.largePassScale == 0.5)
        #expect(video.alphaFormat == .premultiplied)
        #expect(video.temporalSmoothing == 0.6)
        #expect(MatteConfiguration.photo.temporalSmoothing == 0.0)
        #expect(MatteConfiguration(temporalSmoothing: .nan).resolvedTemporalSmoothing == 0.0)
        #expect(MatteConfiguration(temporalSmoothing: 2.0).resolvedTemporalSmoothing == 0.95)
        #expect(MatteConfiguration(temporalSmoothing: -1.0).resolvedTemporalSmoothing == 0.0)
    }

    /// One pipeline: a frame through the session equals the same frame through `MatteProcessor`.
    @Test func frameMatchesProcessor() async throws {
        let frame = Self.makeFrame()
        let mask = Self.makeMask(Self.disc(radius: 20))
        var configuration = MatteConfiguration.photo
        configuration.temporalSmoothing = 0.0

        let session = try VideoMatteSession(configuration: configuration)
        let sessionBytes = Self.bytes(of: try session.process(image: frame, mask: mask))

        let result = try await MatteProcessor().refine(
            image: CIImage(cvPixelBuffer: frame),
            mask: try MaskPixelBuffer.makeImage(mask),
            configuration: configuration
        )
        let processorBytes = Readback.bytes(of: try result.cgImage())   // RGBA

        var maximumDifference = 0
        for pixel in 0..<(Self.width * Self.height) {
            let session = [sessionBytes[pixel * 4 + 2], sessionBytes[pixel * 4 + 1], sessionBytes[pixel * 4], sessionBytes[pixel * 4 + 3]]
            let processor = processorBytes[(pixel * 4)..<(pixel * 4 + 4)]
            for (sessionValue, processorValue) in zip(session, processor) {
                maximumDifference = max(maximumDifference, abs(Int(sessionValue) - Int(processorValue)))
            }
        }
        #expect(maximumDifference <= 2, "maximum difference \(maximumDifference) of 255")
    }

    /// After the first frame, frames reuse every texture and pixel buffer.
    @Test func framesAllocateNothingAfterTheFirst() throws {
        let session = try VideoMatteSession()
        let frame = Self.makeFrame()
        let mask = Self.makeMask(Self.disc(radius: 20))
        _ = try session.process(image: frame, mask: mask)
        let texturesAfterFirst = session.textureAllocationCount
        // The pool may wrap a reused surface in a new buffer object, so count surfaces, not objects.
        var surfaceIDs = Set<IOSurfaceID>()
        for _ in 0..<100 {
            let output = try session.process(image: frame, mask: mask)
            let surface = try #require(CVPixelBufferGetIOSurface(output)?.takeUnretainedValue())
            surfaceIDs.insert(IOSurfaceGetID(surface))
        }
        #expect(session.textureAllocationCount == texturesAfterFirst)
        #expect(session.frameStateAllocationCount == 1)
        #expect(surfaceIDs.count <= 2, "\(surfaceIDs.count) surfaces")
    }

    /// The GPU smoothing over several frames matches the CPU reference.
    @Test func smoothingMatchesCPUReference() throws {
        var generator = SystemRandomNumberGenerator()
        let base = Self.disc(radius: 22)
        let frames = (0..<4).map { _ in base.map { min(max($0 + Float.random(in: -0.25...0.25, using: &generator), 0), 1) } }
        // The reference works on the 8-bit values the GPU receives.
        let quantized = frames.map { $0.map { ($0 * 255).rounded() / 255 } }
        let reference = TemporalSmoothingReference.smooth(quantized, smoothing: 0.7)

        var configuration = MatteConfiguration.photo
        configuration.temporalSmoothing = 0.7
        let session = try VideoMatteSession(configuration: configuration)
        for (frameMask, expected) in zip(frames, reference) {
            let alpha = Self.alpha(of: try session.process(image: Self.makeFrame(), mask: Self.makeMask(frameMask)))
            let maximumDifference = zip(alpha, expected).map { abs($0 - $1) }.max() ?? 0
            #expect(maximumDifference < 0.01, "maximum difference \(maximumDifference)")
        }
    }

    /// Small mask noise on a still scene: frame-to-frame alpha variance drops by more than half.
    @Test func smoothingReducesFlicker() throws {
        func alphaVariance(smoothing: Float) throws -> Float {
            var configuration = MatteConfiguration.photo
            configuration.temporalSmoothing = smoothing
            let session = try VideoMatteSession(configuration: configuration)
            var generator = SeededGenerator(seed: 7)
            let base = Self.disc(radius: 22)
            var outputs: [[Float]] = []
            for _ in 0..<30 {
                let noisy = base.map { min(max($0 + Float.random(in: -0.05...0.05, using: &generator), 0), 1) }
                outputs.append(Self.alpha(of: try session.process(image: Self.makeFrame(), mask: Self.makeMask(noisy))))
            }
            let settled = outputs.dropFirst(5)
            var total: Float = 0
            for pixel in 0..<base.count {
                let values = settled.map { $0[pixel] }
                let mean = values.reduce(0, +) / Float(values.count)
                total += values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)
            }
            return total / Float(base.count)
        }
        let unsmoothed = try alphaVariance(smoothing: 0.0)
        let smoothed = try alphaVariance(smoothing: 0.6)
        #expect(smoothed < unsmoothed * 0.5, "variance \(smoothed) vs \(unsmoothed)")
    }

    /// A large change passes through in one frame, so motion leaves no ghost.
    @Test func largeChangePassesThrough() throws {
        var configuration = MatteConfiguration.photo
        configuration.temporalSmoothing = 0.95
        let session = try VideoMatteSession(configuration: configuration)
        let count = Self.width * Self.height
        _ = try session.process(image: Self.makeFrame(), mask: Self.makeMask(Array(repeating: 0, count: count)))
        let alpha = Self.alpha(of: try session.process(image: Self.makeFrame(), mask: Self.makeMask(Array(repeating: 1, count: count))))
        #expect(alpha.allSatisfy { $0 > 0.99 })
    }

    /// `reset()` and a new frame size drop the previous mask.
    @Test func resetAndSizeChangeForgetThePreviousMask() throws {
        var configuration = MatteConfiguration.photo
        configuration.temporalSmoothing = 0.9
        let session = try VideoMatteSession(configuration: configuration)
        let count = Self.width * Self.height
        let half = Self.makeMask(Array(repeating: 0.5, count: count))
        let higher = Self.makeMask(Array(repeating: 0.6, count: count))

        _ = try session.process(image: Self.makeFrame(), mask: half)
        let smoothed = Self.alpha(of: try session.process(image: Self.makeFrame(), mask: higher))
        #expect(smoothed.allSatisfy { $0 < 0.55 })

        _ = try session.process(image: Self.makeFrame(), mask: half)
        session.reset()
        let afterReset = Self.alpha(of: try session.process(image: Self.makeFrame(), mask: higher))
        #expect(afterReset.allSatisfy { abs($0 - 0.6) < 0.01 })

        let otherWidth = 80
        let otherHeight = 48
        let otherFrame = Self.makeFrame(width: otherWidth, height: otherHeight)
        let otherMask = Self.makeMask(Array(repeating: 0.6, count: otherWidth * otherHeight), width: otherWidth, height: otherHeight)
        let afterResize = Self.alpha(of: try session.process(image: otherFrame, mask: otherMask))
        #expect(afterResize.allSatisfy { abs($0 - 0.6) < 0.01 })
    }

    /// A frame that fails validation leaves the session as it was: same size, previous mask kept.
    @Test func invalidFrameKeepsThePreviousMask() throws {
        let session = try VideoMatteSession(configuration: .video)
        _ = try session.process(image: Self.makeFrame(), mask: Self.makeMask(Self.disc(radius: 20)))
        #expect(session.hasPreviousMask)
        let tooWide = Self.makeFrame(width: 16_385, height: 1)
        #expect(throws: MatteError.invalidImage) {
            _ = try session.process(image: tooWide, mask: Self.makeMask(Self.disc(radius: 20)))
        }
        #expect(session.hasPreviousMask)
        #expect(session.frameStateAllocationCount == 1)
    }

    /// A pooled output buffer must not keep a color tag from an earlier frame that the new frame lacks.
    @Test func outputDropsStaleAttachments() throws {
        let session = try VideoMatteSession(configuration: .video)
        let mask = Self.makeMask(Self.disc(radius: 20))
        let tagged = Self.makeFrame()
        CVBufferSetAttachment(tagged, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        do {
            let first = try session.process(image: tagged, mask: mask)
            #expect(CVBufferCopyAttachment(first, kCVImageBufferColorPrimariesKey, nil) != nil)
        }
        // The pool hands the released buffer out again.
        for _ in 0..<VideoMatteSession.maximumPixelBuffersInUse {
            let output = try session.process(image: Self.makeFrame(), mask: mask)
            #expect(CVBufferCopyAttachment(output, kCVImageBufferColorPrimariesKey, nil) == nil)
        }
    }

    /// A one-component mask has no alpha: frames skip the RGBA mask render and the alpha search.
    @Test func oneComponentMaskSkipsTheChannelStep() throws {
        let session = try VideoMatteSession(configuration: .video)
        _ = try session.process(image: Self.makeFrame(), mask: Self.makeMask(Self.disc(radius: 20)))
        // The alpha search reduces each row to a 1 × height texture; nothing else has that size.
        #expect(!session.poolContains(width: 1, height: Self.height, pixelFormat: .rgba16Float))
    }

    @Test func purgeCachesReleasesTheFrameState() throws {
        let session = try VideoMatteSession(configuration: .video)
        let mask = Self.makeMask(Self.disc(radius: 20))
        _ = try session.process(image: Self.makeFrame(), mask: mask)
        #expect(session.hasFrameState)
        session.purgeCaches()
        #expect(!session.hasFrameState)
        _ = try session.process(image: Self.makeFrame(), mask: mask)
        #expect(session.hasFrameState)
        #expect(session.frameStateAllocationCount == 2)
    }

    @Test func unsupportedFormatsThrow() throws {
        let session = try VideoMatteSession()
        let mask = Self.makeMask(Self.disc(radius: 20))
        let grayFrame = MaskFixtures.makePixelBuffer(width: Self.width, height: Self.height, format: kCVPixelFormatType_OneComponent8) { _, _ in }
        #expect(throws: MatteError.unsupportedPixelFormat(kCVPixelFormatType_OneComponent8)) {
            try session.process(image: grayFrame, mask: mask)
        }
        let halfMask = MaskFixtures.makePixelBuffer(width: Self.width, height: Self.height, format: kCVPixelFormatType_64RGBAHalf) { _, _ in }
        #expect(throws: MatteError.unsupportedPixelFormat(kCVPixelFormatType_64RGBAHalf)) {
            try session.process(image: Self.makeFrame(), mask: halfMask)
        }
    }

    /// A 32BGRA mask is read by its red channel.
    @Test func bgraMaskUsesRedChannel() throws {
        let session = try VideoMatteSession(configuration: .photo)
        let mask = MaskFixtures.makePixelBuffer(width: Self.width, height: Self.height, format: kCVPixelFormatType_32BGRA) { row, rowWidth in
            let bytes = row.assumingMemoryBound(to: UInt8.self)
            for x in 0..<rowWidth {
                bytes[x * 4 + 0] = 0     // blue
                bytes[x * 4 + 1] = 0     // green
                bytes[x * 4 + 2] = 255   // red
                bytes[x * 4 + 3] = 255
            }
        }
        let alpha = Self.alpha(of: try session.process(image: Self.makeFrame(), mask: mask))
        #expect(alpha.allSatisfy { $0 > 0.99 })
    }
}

/// Repeatable noise, so a flicker test measures the same frames each run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
