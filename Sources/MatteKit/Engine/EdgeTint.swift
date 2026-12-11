import Metal
import MetalPerformanceShaders

/// Encodes the edge tint: the edge band takes the hue of the nearest core color and keeps its brightness,
/// never brighter than the brightest core pixel nearby.
///
/// The core is the surely-opaque color mask eroded by `band` pixels, so the tint also reaches blended pixels
/// that a too-wide mask calls opaque, which no color estimate from the mask can see. Only pixels that the
/// photo shows as a mix of the core color and the nearest clear background color are tinted.
///
/// Memory: besides its input it needs six `r16Float` full-size textures and a pull-push pyramid of about two
/// thirds of the image in `rgba16Float`.
final class EdgeTint {
    /// Extra radius of the window that gives the brightest core pixel, beyond the band.
    static let brightnessMargin = 6
    /// Side of the box that smooths the mix test, as for the trust of consistent colors.
    static let gateWindow = 5

    private let filters: FilterCache
    private let fill: PullPushFill
    private let seedsPipeline: any MTLComputePipelineState
    private let gatePipeline: any MTLComputePipelineState
    private let compositePipeline: any MTLComputePipelineState
    private let compositeWithForegroundPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary, filters: FilterCache, fill: PullPushFill) throws {
        self.filters = filters
        self.fill = fill
        seedsPipeline = try ComputeDispatch.makePipeline(named: "edgeTintSeeds", library: library, device: device)
        gatePipeline = try ComputeDispatch.makePipeline(named: "edgeTintGate", library: library, device: device)
        compositePipeline = try ComputeDispatch.makePipeline(
            named: "edgeTintComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: false)
        )
        compositeWithForegroundPipeline = try ComputeDispatch.makePipeline(
            named: "edgeTintComposite",
            library: library,
            device: device,
            constants: ComputeDispatch.foregroundConstants(writesForeground: true)
        )
    }

    /// - Parameters:
    ///   - masks: The color mask defines the core; the output takes its alpha from `masks.alpha`.
    ///   - colors: Straight foreground colors from the color estimation.
    ///   - output: Receives the premultiplied cutout.
    ///   - foreground: Receives the tinted colors with alpha 1, when the caller asks for them.
    func encode(
        image: any MTLTexture,
        masks: PreparedMasks,
        colors: any MTLTexture,
        output: any MTLTexture,
        foreground: (any MTLTexture)?,
        strength: Float,
        band: Int,
        commandBuffer: any MTLCommandBuffer,
        borrow: (Int, Int, MTLPixelFormat) throws -> any MTLTexture
    ) throws {
        let width = image.width
        let height = image.height
        let bandWindow = 2 * band + 1

        let coreMask = try borrow(width, height, .r16Float)
        let clearMask = try borrow(width, height, .r16Float)
        filters.minimum(size: bandWindow).encode(commandBuffer: commandBuffer, sourceTexture: masks.colors, destinationTexture: coreMask)
        filters.maximum(size: bandWindow).encode(commandBuffer: commandBuffer, sourceTexture: masks.colors, destinationTexture: clearMask)
        let filled = try fill.encode(
            image: image,
            minimumMask: coreMask,
            maximumMask: clearMask,
            commandBuffer: commandBuffer,
            borrow: borrow
        )

        let negativeLuminance = try borrow(width, height, .r16Float)
        let core = try borrow(width, height, .r16Float)
        try ComputeDispatch.encode(
            seedsPipeline,
            textures: [image, coreMask, negativeLuminance, core],
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        let brightestCore = try borrow(width, height, .r16Float)
        filters.minimum(size: 2 * (band + Self.brightnessMargin) + 1)
            .encode(commandBuffer: commandBuffer, sourceTexture: negativeLuminance, destinationTexture: brightestCore)
        // The core and its luminance are free after their filters, so they hold the gate and its blur.
        // Metal orders the encoders of one command buffer, which makes the reuse safe.
        let blurredCore = try borrow(width, height, .r16Float)
        filters.clampedBox(size: bandWindow).encode(commandBuffer: commandBuffer, sourceTexture: core, destinationTexture: blurredCore)
        let gate = core
        let blurredGate = negativeLuminance
        try ComputeDispatch.encode(
            gatePipeline,
            textures: [image, coreMask, clearMask, filled.subject, filled.background, gate],
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        filters.clampedBox(size: Self.gateWindow).encode(commandBuffer: commandBuffer, sourceTexture: gate, destinationTexture: blurredGate)

        var textures = [image, masks.alpha, coreMask, filled.subject, brightestCore, blurredCore, blurredGate, colors, output]
        if let foreground {
            textures.append(foreground)
        }
        try ComputeDispatch.encode(
            foreground == nil ? compositePipeline : compositeWithForegroundPipeline,
            textures: textures,
            parameter: strength,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
    }
}
