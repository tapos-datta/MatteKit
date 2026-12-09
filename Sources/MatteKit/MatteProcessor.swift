import CoreGraphics
import CoreImage
import Metal

/// Refines cutouts on the GPU. Create one processor and reuse it: it caches pipelines and textures.
///
/// Concurrent calls are safe. Each call borrows its own textures from the pool and returns them when the GPU
/// is done, so calls that interleave at the GPU wait never share a texture.
public actor MatteProcessor {
    private let engine: MatteEngine

    public init(device: (any MTLDevice)? = nil) throws {
        engine = try MatteEngine(device: device)
    }

    /// Cleans the edge colors of `image` with `mask` and attaches the mask as alpha.
    ///
    /// - Parameters:
    ///   - image: The source photo. Its alpha is ignored.
    ///   - mask: The matte. MatteKit reads its red channel as stored values (0 = background, 1 = foreground).
    ///     It is scaled to the image extent when the sizes differ. A mask with an infinite extent is cropped.
    public func refine(
        image: CIImage,
        mask: CIImage,
        configuration: MatteConfiguration = .photo
    ) async throws -> MatteResult {
        let input = try engine.colorPipeline.prepare(image: image, mask: mask, maximumSide: engine.maximumTextureSide)
        guard let commandBuffer = engine.commandQueue.makeCommandBuffer() else {
            throw MatteError.commandBufferFailed("The command queue returned no command buffer.")
        }

        let job = try engine.encodeRefinement(input: input, configuration: configuration, commandBuffer: commandBuffer)

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                commandBuffer.addCompletedHandler { completedBuffer in
                    if let error = completedBuffer.error {
                        continuation.resume(throwing: MatteError.commandBufferFailed(error.localizedDescription))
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

    /// Releases pooled GPU textures, for example on a memory warning.
    public func purgeCaches() {
        engine.texturePool.purge()
    }

    /// Number of textures that the pool has created. Tests use it to prove reuse.
    var textureAllocationCount: Int {
        engine.texturePool.allocationCount
    }

    /// Bytes of the textures that wait in the pool. Tests use it to prove that other sizes are released.
    var pooledTextureBytes: Int {
        engine.texturePool.availableBytes
    }
}
