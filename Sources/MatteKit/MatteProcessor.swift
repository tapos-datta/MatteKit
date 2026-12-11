import CoreGraphics
import CoreImage
import Metal

/// Refines cutouts on the GPU. Create one processor and reuse it: it caches pipelines and textures.
///
/// Concurrent calls are safe. The processor runs one refinement on the GPU at a time and lets the others wait
/// in order: each refinement holds its full set of textures, so parallel ones would add up their memory, and
/// the GPU runs them one after the other anyway.
public actor MatteProcessor {
    private let engine: MatteEngine
    private var isRefining = false
    private var waitingRefinements: [CheckedContinuation<Void, Never>] = []
    /// Memory that the app can still use. Tests replace it to check the memory error.
    var availableMemory: @Sendable () -> Int? = { MemoryEstimate.availableBytes() }
    /// Largest number of refinements that ran on the GPU at the same time. Tests use it.
    private(set) var peakConcurrentRefinements = 0
    private var runningRefinements = 0

    public init(device: (any MTLDevice)? = nil) throws {
        engine = try MatteEngine(device: device)
    }

    /// Cleans the edge colors of `image` with `mask` and attaches the mask as alpha.
    ///
    /// - Parameters:
    ///   - image: The source photo. Its alpha is ignored; a pixel with alpha 0 has no color and counts as black.
    ///   - mask: The matte, as stored values (0 = background, 1 = foreground): its alpha when it has
    ///     transparency, otherwise its red channel. `configuration.maskChannel` can choose.
    ///     It is scaled to the image extent when the sizes differ. A mask with an infinite extent is cropped.
    ///
    /// - Throws: `MatteError.insufficientMemory` when the refinement needs more memory than the app has (iOS),
    ///   `CancellationError` when the task is cancelled before the result is ready, and other `MatteError` cases.
    public func refine(
        image: CIImage,
        mask: CIImage,
        configuration: MatteConfiguration = .photo
    ) async throws -> MatteResult {
        try Task.checkCancellation()
        let input = try engine.colorPipeline.prepare(image: image, mask: mask, maximumSide: engine.maximumTextureSide)

        await beginRefinement()
        defer { endRefinement() }
        try Task.checkCancellation()
        let required = MemoryEstimate.bytes(width: input.width, height: input.height, configuration: configuration)
        if let systemAvailable = availableMemory() {
            // The system already counts the pooled textures as used; the ones this image reuses are free for it.
            let available = systemAvailable + engine.texturePool.reusableBytes(width: input.width, height: input.height)
            if required > available {
                throw MatteError.insufficientMemory(required: required, available: available)
            }
        }

        guard let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            throw MatteError.commandBufferFailed("The command queue returned no command buffer.")
        }
        let job = try engine.encodeRefinement(input: input, configuration: configuration, commandBuffer: commandBuffer)

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                commandBuffer.addCompletedHandler { completedBuffer in
                    if let error = completedBuffer.error {
                        continuation.resume(throwing: Self.matteError(for: error, required: required))
                    } else {
                        continuation.resume()
                    }
                }
                commandBuffer.commit()
            }
        } catch {
            engine.texturePool.checkIn(job.borrowedTextures)
            throw error
        }
        engine.texturePool.checkIn(job.borrowedTextures)
        try Task.checkCancellation()

        let colorPipeline = engine.colorPipeline
        let output = colorPipeline.makeOutputImage(from: job.output, origin: input.origin)
        return MatteResult(
            image: output,
            mask: colorPipeline.makeMaskImage(from: output),
            foreground: job.foreground.map { colorPipeline.makeOutputImage(from: $0, origin: input.origin) },
            colorSpace: input.outputColorSpace,
            alphaFormat: configuration.alphaFormat,
            colorPipeline: colorPipeline
        )
    }

    /// Makes a mask with `provider`, then refines `image` with it.
    ///
    /// - Throws: `MatteError.noForegroundFound` when the provider finds no subject.
    public func cutout(
        image: CIImage,
        provider: some MaskProvider = VisionMaskProvider(),
        configuration: MatteConfiguration? = nil
    ) async throws -> MatteResult {
        let mask = try await provider.mask(for: image)
        return try await refine(image: image, mask: mask, configuration: configuration ?? provider.recommendedConfiguration)
    }

    /// Cleans the edge colors of `image` with `mask`. See `refine(image:mask:configuration:)` for `CIImage`.
    public func refine(
        image: CGImage,
        mask: CGImage,
        configuration: MatteConfiguration = .photo
    ) async throws -> MatteResult {
        try await refine(image: CIImage(cgImage: image), mask: CIImage(cgImage: mask), configuration: configuration)
    }

    /// Replaces the memory check's source of available memory. Tests use it.
    func setAvailableMemory(_ provider: @escaping @Sendable () -> Int?) {
        availableMemory = provider
    }

    /// Waits until no other refinement runs on the GPU. Waiting calls start in the order they arrived.
    private func beginRefinement() async {
        if isRefining {
            await withCheckedContinuation { waitingRefinements.append($0) }
        } else {
            isRefining = true
        }
        runningRefinements += 1
        peakConcurrentRefinements = max(peakConcurrentRefinements, runningRefinements)
    }

    private func endRefinement() {
        runningRefinements -= 1
        if waitingRefinements.isEmpty {
            isRefining = false
        } else {
            waitingRefinements.removeFirst().resume()
        }
    }

    /// Maps a command buffer error to the cases that a caller can act on.
    static func matteError(for error: any Error, required: Int) -> MatteError {
        let error = error as NSError
        guard error.domain == MTLCommandBufferErrorDomain else {
            return .commandBufferFailed(error.localizedDescription)
        }
        switch MTLCommandBufferError.Code(rawValue: UInt(error.code)) {
        case .notPermitted:
            return .gpuNotPermitted
        case .outOfMemory:
            return .insufficientMemory(required: required, available: nil)
        default:
            return .commandBufferFailed(error.localizedDescription)
        }
    }

    /// Releases pooled GPU textures, for example on a memory warning.
    public func purgeCaches() {
        engine.texturePool.purge()
    }

    /// Number of textures that the pool has created. Tests use it to prove reuse.
    var textureAllocationCount: Int {
        engine.texturePool.allocationCount
    }

    /// Bytes of pooled textures that a refinement of this size reuses. Tests use it.
    func reusableTextureBytes(width: Int, height: Int) -> Int {
        engine.texturePool.reusableBytes(width: width, height: height)
    }

    /// Bytes of the textures that wait in the pool. Tests use it to prove that other sizes are released.
    var pooledTextureBytes: Int {
        engine.texturePool.availableBytes
    }
}
