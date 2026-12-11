import CoreImage
import Metal
import MetalPerformanceShaders

/// Textures of one encoded refinement.
struct RefinementJob {
    /// Linear Display P3, premultiplied, the size of the input image. Not pooled: the result keeps it.
    let output: any MTLTexture
    /// Decontaminated foreground with alpha 1, when the configuration asks for it. Not pooled.
    let foreground: (any MTLTexture)?
    /// Pool textures to return after the command buffer completes.
    let borrowedTextures: [any MTLTexture]
}

/// Encodes a refinement on Metal: mask preparation, foreground colors by `ConsistentColors` or by two-pass
/// Blur-Fusion (Forte and Pitié, "Approximate Fast Foreground Colour Estimation", ICIP 2021), then the
/// optional `EdgeTint`.
///
/// One Blur-Fusion pass with box kernel `r` and current estimates `F` and `B`:
///
///     F̄  = blur(F·α) / blur(α)
///     B̄  = blur(B·(1 − α)) / blur(1 − α)
///     F' = clamp(F̄ + α·(I − α·F̄ − (1 − α)·B̄), 0, 1)
///
/// The first pass starts with `F = B = I` and a large kernel. The second pass uses its `F'` and `B̄` with a
/// small kernel. Both passes use `α = mask^colorMaskExponent` of the color mask; the cutout takes its alpha
/// from the output alpha mask.
/// The box filters pad with zeros. Because every blurred color is divided by its blurred
/// weight, the padding cancels, and border pixels average only the pixels inside the image.
final class MatteEngine {
    let device: any MTLDevice
    let commandQueue: any MTLCommandQueue
    let colorPipeline: ColorPipeline
    let texturePool: TexturePool
    let maximumTextureSide = 16_384

    private let filters: FilterCache
    private let maskPreparation: MaskPreparation
    private let consistentColors: ConsistentColors
    private let edgeTint: EdgeTint
    private let packInitialPipeline: any MTLComputePipelineState
    private let fuseAndPackPipeline: any MTLComputePipelineState
    private let fuseAndCompositePipeline: any MTLComputePipelineState
    private let fuseAndCompositeWithForegroundPipeline: any MTLComputePipelineState

    init(device requestedDevice: (any MTLDevice)?) throws {
        guard let device = requestedDevice ?? MTLCreateSystemDefaultDevice() else {
            throw MatteError.metalUnavailable
        }
        guard let commandQueue = device.makeCommandQueue() else {
            throw MatteError.metalUnavailable
        }
        self.device = device
        self.commandQueue = commandQueue
        colorPipeline = ColorPipeline(commandQueue: commandQueue)
        texturePool = TexturePool(device: device)
        filters = FilterCache(device: device)

        let library = try Self.makeShaderLibrary(device: device)
        maskPreparation = try MaskPreparation(device: device, library: library, filters: filters)
        let fill = try PullPushFill(device: device, library: library)
        consistentColors = try ConsistentColors(device: device, library: library, filters: filters, fill: fill)
        edgeTint = try EdgeTint(device: device, library: library, filters: filters, fill: fill)
        packInitialPipeline = try ComputeDispatch.makePipeline(named: "packInitial", library: library, device: device)
        fuseAndPackPipeline = try ComputeDispatch.makePipeline(named: "fuseAndPack", library: library, device: device)
        fuseAndCompositePipeline = try ComputeDispatch.makePipeline(
            named: "fuseAndComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: false)
        )
        fuseAndCompositeWithForegroundPipeline = try ComputeDispatch.makePipeline(
            named: "fuseAndComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: true)
        )
    }

    /// - Parameters:
    ///   - output: Receives the cutout. `nil` makes a new texture, which a photo result keeps; a video session
    ///     passes its own texture, so frames allocate nothing.
    ///   - temporal: The previous frame's mask, for video. `nil` for photos.
    ///   - maskIsOpaque: The mask has no alpha by its format, such as a one-component pixel buffer. Its red
    ///     channel is then rendered straight into the mask texture, without the RGBA render and the channel step.
    func encodeRefinement(
        input: PreparedInput,
        configuration: MatteConfiguration,
        output providedOutput: (any MTLTexture)? = nil,
        temporal: TemporalMask? = nil,
        maskIsOpaque: Bool = false,
        commandBuffer: any MTLCommandBuffer
    ) throws -> RefinementJob {
        let width = input.width
        let height = input.height
        var borrowed: [any MTLTexture] = []
        func checkOut(_ textureWidth: Int, _ textureHeight: Int, _ format: MTLPixelFormat) throws -> any MTLTexture {
            let texture = try texturePool.checkOut(width: textureWidth, height: textureHeight, pixelFormat: format)
            borrowed.append(texture)
            return texture
        }

        do {
            let imageTexture = try checkOut(width, height, .rgba16Float)
            colorPipeline.encodeImage(input, into: imageTexture, commandBuffer: commandBuffer)
            let uploadedMask: any MTLTexture
            if maskIsOpaque && configuration.maskChannel != .alpha {
                uploadedMask = try checkOut(width, height, .r16Float)
                colorPipeline.encodeMask(input, into: uploadedMask, commandBuffer: commandBuffer)
            } else {
                let renderedMask = try checkOut(width, height, .rgba16Float)
                colorPipeline.encodeMask(input, into: renderedMask, commandBuffer: commandBuffer)
                uploadedMask = try maskPreparation.encodeChannel(
                    rendered: renderedMask,
                    channel: configuration.maskChannel,
                    commandBuffer: commandBuffer,
                    borrow: checkOut
                )
            }
            let masks = try maskPreparation.encode(
                image: imageTexture,
                mask: uploadedMask,
                configuration: configuration,
                temporal: temporal,
                commandBuffer: commandBuffer,
                borrow: checkOut
            )

            let output = try providedOutput ?? makeOutputTexture(width: width, height: height)
            let foreground = configuration.outputsForeground ? try makeOutputTexture(width: width, height: height) : nil
            // With the edge tint, the color estimation writes its straight colors into a pooled texture and the
            // tint writes the output after it. Metal runs the encoders of one command buffer in order.
            let tintStrength = configuration.resolvedEdgeTint
            let estimatedColors = tintStrength > 0.0 ? try checkOut(width, height, .rgba16Float) : foreground
            switch configuration.colorEstimation {
            case .consistent(let protectsSubject):
                try consistentColors.encode(
                    image: imageTexture,
                    masks: masks,
                    output: output,
                    foreground: estimatedColors,
                    protectsSubject: protectsSubject,
                    commandBuffer: commandBuffer,
                    borrow: checkOut
                )
            case .blurFusion:
                try encodeBlurFusion(
                    image: imageTexture,
                    masks: masks,
                    output: output,
                    foreground: estimatedColors,
                    configuration: configuration,
                    commandBuffer: commandBuffer,
                    borrow: checkOut
                )
            }
            if tintStrength > 0.0, let estimatedColors {
                try edgeTint.encode(
                    image: imageTexture,
                    masks: masks,
                    colors: estimatedColors,
                    output: output,
                    foreground: foreground,
                    strength: tintStrength,
                    band: MatteConfiguration.edgeTintBand(shortSide: min(width, height)),
                    commandBuffer: commandBuffer,
                    borrow: checkOut
                )
            }
            return RefinementJob(output: output, foreground: foreground, borrowedTextures: borrowed)
        } catch {
            texturePool.checkIn(borrowed)
            throw error
        }
    }

    private func encodeBlurFusion(
        image: any MTLTexture,
        masks: PreparedMasks,
        output: any MTLTexture,
        foreground: (any MTLTexture)?,
        configuration: MatteConfiguration,
        commandBuffer: any MTLCommandBuffer,
        borrow: (Int, Int, MTLPixelFormat) throws -> any MTLTexture
    ) throws {
        let width = image.width
        let height = image.height
        let mask = masks.colors
        let colorExponent = configuration.resolvedColorMaskExponent
        let scale = configuration.resolvedLargePassScale
        let largeWidth = max(1, Int((Float(width) * scale).rounded()))
        let largeHeight = max(1, Int((Float(height) * scale).rounded()))
        let isReduced = largeWidth != width || largeHeight != height

        let fullLargeKernel = configuration.resolvedLargeKernelSize(shortSide: min(width, height))
        let largeKernel = isReduced
            ? MatteConfiguration.oddKernelSize(Int((Float(fullLargeKernel) * scale).rounded()), minimum: 3)
            : fullLargeKernel

        // Large pass, optionally at reduced resolution.
        var largeImage = image
        var largeMask = mask
        if isReduced {
            largeImage = try borrow(largeWidth, largeHeight, .rgba16Float)
            largeMask = try borrow(largeWidth, largeHeight, .r16Float)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: image, destinationTexture: largeImage)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: largeMask)
        }
        let weightedForeground = try borrow(largeWidth, largeHeight, .rgba16Float)
        let weightedBackground = try borrow(largeWidth, largeHeight, .rgba16Float)
        try ComputeDispatch.encode(
            packInitialPipeline,
            textures: [largeImage, largeMask, weightedForeground, weightedBackground],
            parameter: colorExponent,
            width: largeWidth,
            height: largeHeight,
            commandBuffer: commandBuffer
        )
        let blurredForeground = try borrow(largeWidth, largeHeight, .rgba16Float)
        let blurredBackground = try borrow(largeWidth, largeHeight, .rgba16Float)
        let largeBox = filters.box(size: largeKernel)
        largeBox.encode(commandBuffer: commandBuffer, sourceTexture: weightedForeground, destinationTexture: blurredForeground)
        largeBox.encode(commandBuffer: commandBuffer, sourceTexture: weightedBackground, destinationTexture: blurredBackground)

        var fullBlurredForeground = blurredForeground
        var fullBlurredBackground = blurredBackground
        if isReduced {
            fullBlurredForeground = try borrow(width, height, .rgba16Float)
            fullBlurredBackground = try borrow(width, height, .rgba16Float)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: blurredForeground, destinationTexture: fullBlurredForeground)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: blurredBackground, destinationTexture: fullBlurredBackground)
        }

        // The full-resolution weighted textures are free after the large blur, so the second pass reuses
        // them. Metal orders the encoders of one command buffer, which makes the reuse safe.
        let packedForeground = isReduced ? try borrow(width, height, .rgba16Float) : weightedForeground
        let packedBackground = isReduced ? try borrow(width, height, .rgba16Float) : weightedBackground
        try ComputeDispatch.encode(
            fuseAndPackPipeline,
            textures: [image, mask, fullBlurredForeground, fullBlurredBackground, packedForeground, packedBackground],
            parameter: colorExponent,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )

        // Small pass at full resolution. Its blur writes into the large-pass textures, which are free now.
        let smallBox = filters.box(size: configuration.resolvedSmallKernelSize)
        smallBox.encode(commandBuffer: commandBuffer, sourceTexture: packedForeground, destinationTexture: fullBlurredForeground)
        smallBox.encode(commandBuffer: commandBuffer, sourceTexture: packedBackground, destinationTexture: fullBlurredBackground)

        var compositeTextures = [image, mask, fullBlurredForeground, fullBlurredBackground, output, masks.alpha]
        if let foreground {
            compositeTextures.append(foreground)
        }
        try ComputeDispatch.encode(
            foreground != nil ? fuseAndCompositeWithForegroundPipeline : fuseAndCompositePipeline,
            textures: compositeTextures,
            parameter: colorExponent,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
    }

    // MARK: - Helpers

    /// A texture outside the pool, for a result that outlives the refinement or for state that a video
    /// session keeps between frames.
    func makeOutputTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat = .rgba16Float) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MatteError.outputCreationFailed
        }
        return texture
    }

    private static func makeShaderLibrary(device: any MTLDevice) throws -> any MTLLibrary {
        do {
            return try device.makeLibrary(source: MatteShaderSource.code, options: nil)
        } catch {
            throw MatteError.shaderLibraryFailed(error.localizedDescription)
        }
    }
}
