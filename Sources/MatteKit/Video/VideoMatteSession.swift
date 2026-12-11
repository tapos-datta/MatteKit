import CoreImage
import CoreVideo
import Metal

/// Refines a stream of video frames with the same pipeline as `MatteProcessor`, plus temporal smoothing.
///
/// Create one session per stream and call it from one serial queue, such as the capture queue. The session is
/// not thread-safe: it keeps the previous frame's mask and reuses its textures and pixel buffers, so after the
/// first frame of a size it allocates nothing.
///
/// ```swift
/// let session = try VideoMatteSession(configuration: .video)
/// let cutout = try session.process(image: cameraFrame, mask: personMask)
/// ```
public final class VideoMatteSession {
    /// Settings for the next frame. A change takes effect at once; the previous mask is kept.
    ///
    /// `outputsForeground` is ignored: a frame returns only the cutout.
    public var configuration: MatteConfiguration

    /// Pixel buffers that the caller may hold at once. One more frame fails with `outputCreationFailed`
    /// until the caller releases one.
    public static let maximumPixelBuffersInUse = 6

    private let engine: MatteEngine
    private var state: FrameState?

    /// Textures and buffers for one frame size.
    private struct FrameState {
        let width: Int
        let height: Int
        let output: any MTLTexture
        /// Two masks that swap roles each frame: one holds the previous mask while the other receives the new one.
        let masks: [any MTLTexture]
        let pixelBufferPool: CVPixelBufferPool
        var newestMaskIndex: Int?
    }

    public init(configuration: MatteConfiguration = .video, device: (any MTLDevice)? = nil) throws {
        self.configuration = configuration
        engine = try MatteEngine(device: device)
    }

    /// Refines one frame and returns the cutout in `configuration.alphaFormat`. Blocks until the GPU is done.
    ///
    /// - Parameters:
    ///   - image: A `32BGRA` frame. Its color space attachment is used; without one, sRGB.
    ///   - mask: `OneComponent8`, `OneComponent16Half`, `OneComponent32Float` or `32BGRA` (red channel), with
    ///     0 for background and 1 for foreground. It is scaled to the frame when the sizes differ.
    /// - Returns: A `32BGRA` pixel buffer of the frame's size and color space, from a pool.
    /// - Throws: `MatteError.unsupportedPixelFormat` for other formats.
    public func process(image: CVPixelBuffer, mask: CVPixelBuffer) throws -> CVPixelBuffer {
        let imageFormat = CVPixelBufferGetPixelFormatType(image)
        guard imageFormat == kCVPixelFormatType_32BGRA else {
            throw MatteError.unsupportedPixelFormat(imageFormat)
        }
        let maskImage = try MaskPixelBuffer.makeImage(mask)
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)

        // Validate the frame before the session changes: a bad frame must not replace the state of the
        // current size and lose the previous mask.
        let colorPipeline = engine.colorPipeline
        let input = try colorPipeline.prepare(
            image: CIImage(cvPixelBuffer: image),
            mask: maskImage,
            maximumSide: engine.maximumTextureSide
        )
        var frameState = try currentState(width: width, height: height)
        var frameConfiguration = configuration
        frameConfiguration.outputsForeground = false

        let smoothing = frameConfiguration.resolvedTemporalSmoothing
        var temporal: TemporalMask?
        var destinationIndex: Int?
        if smoothing > 0.0 {
            let index = frameState.newestMaskIndex.map { 1 - $0 } ?? 0
            temporal = TemporalMask(
                previous: frameState.newestMaskIndex.map { frameState.masks[$0] },
                destination: frameState.masks[index],
                smoothing: smoothing
            )
            destinationIndex = index
        }

        guard let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            throw MatteError.commandBufferFailed("The command queue returned no command buffer.")
        }
        // A one-component mask has no alpha, so each frame skips the RGBA render and the alpha search.
        let job = try engine.encodeRefinement(
            input: input,
            configuration: frameConfiguration,
            output: frameState.output,
            temporal: temporal,
            maskIsOpaque: MaskPixelBuffer.supportedFormats.contains(CVPixelBufferGetPixelFormatType(mask)),
            commandBuffer: commandBuffer
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        engine.texturePool.checkIn(job.borrowedTextures)
        if let error = commandBuffer.error {
            throw MatteError.commandBufferFailed(error.localizedDescription)
        }

        // With smoothing off there is no history; turning it on again starts from the next frame.
        frameState.newestMaskIndex = destinationIndex
        state = frameState

        let pixelBuffer = try makePixelBuffer(from: frameState.pixelBufferPool)
        // A pooled buffer keeps the attachments of its last frame. Propagation only adds and overwrites, so a
        // color space that the new frame lacks would survive without the removal.
        CVBufferRemoveAllAttachments(pixelBuffer)
        CVBufferPropagateAttachments(image, pixelBuffer)
        try colorPipeline.render(
            colorPipeline.makeOutputImage(from: frameState.output, origin: .zero),
            to: pixelBuffer,
            colorSpace: input.outputColorSpace,
            alphaFormat: frameConfiguration.alphaFormat
        )
        return pixelBuffer
    }

    /// Forgets the previous mask, for example after a cut or a camera switch. A size change does this too.
    public func reset() {
        state?.newestMaskIndex = nil
    }

    /// Releases pooled textures, the output texture, the masks and the pixel buffer pool, for example on a
    /// memory warning. The next frame allocates them again and starts without a previous mask. Pixel buffers
    /// that the caller still holds stay valid.
    public func purgeCaches() {
        engine.texturePool.purge()
        state = nil
    }

    /// True while the session holds the textures and pixel buffer pool of a frame size. Tests use it.
    var hasFrameState: Bool {
        state != nil
    }

    /// True while the session holds the previous frame's mask. Tests use it.
    var hasPreviousMask: Bool {
        state?.newestMaskIndex != nil
    }

    // MARK: - Counters for tests

    var textureAllocationCount: Int {
        engine.texturePool.allocationCount
    }

    func poolContains(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> Bool {
        engine.texturePool.contains(width: width, height: height, pixelFormat: pixelFormat)
    }

    private(set) var frameStateAllocationCount = 0

    // MARK: - Helpers

    private func currentState(width: Int, height: Int) throws -> FrameState {
        if let state, state.width == width, state.height == height {
            return state
        }
        // A new size has no usable history, and the pooled textures of the old size are released at the
        // next check-in.
        let newState = FrameState(
            width: width,
            height: height,
            output: try engine.makeOutputTexture(width: width, height: height),
            masks: [
                try engine.makeOutputTexture(width: width, height: height, pixelFormat: .r16Float),
                try engine.makeOutputTexture(width: width, height: height, pixelFormat: .r16Float),
            ],
            pixelBufferPool: try Self.makePixelBufferPool(width: width, height: height),
            newestMaskIndex: nil
        )
        frameStateAllocationCount += 1
        state = newState
        return newState
    }

    private static func makePixelBufferPool(width: Int, height: Int) throws -> CVPixelBufferPool {
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, bufferAttributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw MatteError.outputCreationFailed }
        return pool
    }

    private func makePixelBuffer(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        // The threshold stops the pool from growing without limit when a caller keeps every frame.
        let auxiliaryAttributes = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.maximumPixelBuffersInUse]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            nil,
            pool,
            auxiliaryAttributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { throw MatteError.outputCreationFailed }
        return pixelBuffer
    }
}
