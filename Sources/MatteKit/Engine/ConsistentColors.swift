import Metal
import MetalPerformanceShaders

/// Encodes consistent edge colors: a pull-push fill of the sure subject and sure background colors, then a
/// per-pixel estimate that removes only background the photo shows.
///
/// Memory: the pyramid starts at half resolution, because the full-resolution seeds and the last push step
/// are computed inside the full-size kernels. Besides the image and mask it needs two `r16Float` masks, two
/// `r16Float` trust textures and two `rgba16Float` pyramids of about a third of the image each.
final class ConsistentColors {
    /// Side of the square windows that define sure seeds: an erosion by 2 px.
    static let seedWindow = 5
    /// Side of the box that smooths the trust map.
    static let trustWindow = 5

    private let filters: FilterCache
    private let fill: PullPushFill
    private let trustPipeline: any MTLComputePipelineState
    private let compositePipeline: any MTLComputePipelineState
    private let compositeWithForegroundPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary, filters: FilterCache, fill: PullPushFill) throws {
        self.filters = filters
        self.fill = fill
        trustPipeline = try ComputeDispatch.makePipeline(named: "consistentTrust", library: library, device: device)
        compositePipeline = try ComputeDispatch.makePipeline(
            named: "consistentComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: false)
        )
        compositeWithForegroundPipeline = try ComputeDispatch.makePipeline(
            named: "consistentComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: true)
        )
    }

    func encode(
        image: any MTLTexture,
        masks: PreparedMasks,
        output: any MTLTexture,
        foreground: (any MTLTexture)?,
        protectsSubject: Bool,
        commandBuffer: any MTLCommandBuffer,
        borrow: (Int, Int, MTLPixelFormat) throws -> any MTLTexture
    ) throws {
        let width = image.width
        let height = image.height
        let mask = masks.colors

        let minimumMask = try borrow(width, height, .r16Float)
        let maximumMask = try borrow(width, height, .r16Float)
        filters.minimum(size: Self.seedWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: minimumMask)
        filters.maximum(size: Self.seedWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: maximumMask)
        let filled = try fill.encode(
            image: image,
            minimumMask: minimumMask,
            maximumMask: maximumMask,
            commandBuffer: commandBuffer,
            borrow: borrow
        )

        let trust = try borrow(width, height, .r16Float)
        try ComputeDispatch.encode(
            trustPipeline,
            textures: [image, minimumMask, maximumMask, filled.subject, filled.background, trust],
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        let blurredTrust = try borrow(width, height, .r16Float)
        filters.clampedBox(size: Self.trustWindow).encode(commandBuffer: commandBuffer, sourceTexture: trust, destinationTexture: blurredTrust)

        var textures = [image, mask, minimumMask, maximumMask, filled.subject, filled.background, blurredTrust, output, masks.alpha]
        if let foreground {
            textures.append(foreground)
        }
        try ComputeDispatch.encode(
            foreground == nil ? compositePipeline : compositeWithForegroundPipeline,
            textures: textures,
            parameter: protectsSubject ? 1.0 : 0.0,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
    }
}
