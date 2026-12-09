import Metal
import MetalPerformanceShaders

/// Textures that carry a video mask from one frame to the next. The session owns them, not the pool.
struct TemporalMask {
    /// The previous frame's final mask, or `nil` for the first frame after a reset.
    let previous: (any MTLTexture)?
    /// Receives this frame's final mask, which becomes `previous` of the next frame.
    let destination: any MTLTexture
    let smoothing: Float
}

/// Encodes the optional mask stages that run before foreground estimation:
/// guided filter, then edge shift, then feather, then inward feather, then temporal smoothing for video.
/// A stage that is off encodes nothing.
final class MaskPreparation {
    typealias Borrow = (_ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> any MTLTexture

    private let filters: FilterCache
    private let statisticsPipeline: any MTLComputePipelineState
    private let coefficientsPipeline: any MTLComputePipelineState
    private let reconstructPipeline: any MTLComputePipelineState
    private let blendPipeline: any MTLComputePipelineState
    private let minimumPipeline: any MTLComputePipelineState
    private let temporalSmoothPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary, filters: FilterCache) throws {
        self.filters = filters
        statisticsPipeline = try ComputeDispatch.makePipeline(named: "guidedStatistics", library: library, device: device)
        coefficientsPipeline = try ComputeDispatch.makePipeline(named: "guidedCoefficients", library: library, device: device)
        reconstructPipeline = try ComputeDispatch.makePipeline(named: "guidedReconstruct", library: library, device: device)
        blendPipeline = try ComputeDispatch.makePipeline(named: "blendMasks", library: library, device: device)
        minimumPipeline = try ComputeDispatch.makePipeline(named: "minimumMasks", library: library, device: device)
        temporalSmoothPipeline = try ComputeDispatch.makePipeline(named: "temporalSmooth", library: library, device: device)
    }

    /// Returns the prepared mask: `mask` itself when every stage is off, `temporal.destination` for video,
    /// otherwise a borrowed texture.
    func encode(
        image: any MTLTexture,
        mask: any MTLTexture,
        configuration: MatteConfiguration,
        temporal: TemporalMask? = nil,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        var current = mask
        if case .guidedFilter(let radius, let epsilon) = configuration.maskRefinement {
            let plan = GuidedFilterPlan(radius: radius, epsilon: epsilon, width: image.width, height: image.height)
            current = try encodeGuidedFilter(image: image, mask: current, plan: plan, commandBuffer: commandBuffer, borrow: borrow)
        }

        let shift = configuration.resolvedEdgeShift
        if shift != 0.0 {
            current = try encodeShift(mask: current, shift: shift, commandBuffer: commandBuffer, borrow: borrow)
        }

        let feather = configuration.resolvedEdgeFeather
        if feather > 0.0 {
            let feathered = try borrow(current.width, current.height, .r16Float)
            filters.gaussian(sigma: feather).encode(commandBuffer: commandBuffer, sourceTexture: current, destinationTexture: feathered)
            current = feathered
        }

        let inwardWidth = configuration.resolvedInwardFeatherWidth(longSide: max(current.width, current.height))
        if inwardWidth > 0.0 {
            current = try encodeInwardFeather(mask: current, width: inwardWidth, commandBuffer: commandBuffer, borrow: borrow)
        }

        if let temporal {
            // The first frame has no history: compared with itself, it passes through unchanged.
            try ComputeDispatch.encode(
                temporalSmoothPipeline,
                textures: [temporal.previous ?? current, current, temporal.destination],
                parameter: temporal.smoothing,
                width: current.width,
                height: current.height,
                commandBuffer: commandBuffer
            )
            current = temporal.destination
        }
        return current
    }

    /// Antialias, spread the edge with sigma = width / 2, then keep the minimum, so only the inner half of
    /// the fade remains. Both blurs clamp at the image border, so a subject touching it does not fade there.
    private func encodeInwardFeather(
        mask: any MTLTexture,
        width: Float,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        let antialiased = try borrow(mask.width, mask.height, .r16Float)
        let spread = try borrow(mask.width, mask.height, .r16Float)
        let output = try borrow(mask.width, mask.height, .r16Float)
        filters.gaussian(sigma: MatteConfiguration.inwardFeatherAntialiasSigma)
            .encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: antialiased)
        filters.gaussian(sigma: width / 2.0).encode(commandBuffer: commandBuffer, sourceTexture: antialiased, destinationTexture: spread)
        try ComputeDispatch.encode(
            minimumPipeline,
            textures: [spread, antialiased, output],
            width: mask.width,
            height: mask.height,
            commandBuffer: commandBuffer
        )
        return output
    }

    private func encodeGuidedFilter(
        image: any MTLTexture,
        mask: any MTLTexture,
        plan: GuidedFilterPlan,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        let width = plan.guideWidth
        let height = plan.guideHeight
        var guideImage = image
        var guideMask = mask
        if width != image.width || height != image.height {
            guideImage = try borrow(width, height, .rgba16Float)
            guideMask = try borrow(width, height, .r16Float)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: image, destinationTexture: guideImage)
            filters.bilinearScale.encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: guideMask)
        }

        // Variances are differences of nearly equal means, which half precision cannot hold.
        let statistics = try (0..<4).map { _ in try borrow(width, height, .rgba32Float) }
        let blurred = try (0..<4).map { _ in try borrow(width, height, .rgba32Float) }
        try ComputeDispatch.encode(
            statisticsPipeline,
            textures: [guideImage, guideMask] + statistics,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        let box = filters.box(size: plan.kernelSize)
        for (source, destination) in zip(statistics, blurred) {
            box.encode(commandBuffer: commandBuffer, sourceTexture: source, destinationTexture: destination)
        }

        // The raw statistics are free after the blur, so they hold the coefficients and their blur.
        let coefficients = statistics[0]
        let blurredCoefficients = statistics[1]
        try ComputeDispatch.encode(
            coefficientsPipeline,
            textures: blurred + [coefficients],
            parameter: plan.epsilon,
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        box.encode(commandBuffer: commandBuffer, sourceTexture: coefficients, destinationTexture: blurredCoefficients)

        // Limits: the result may differ from the input mask only within one window of an edge.
        let lowerLimit = try borrow(width, height, .r16Float)
        let upperLimit = try borrow(width, height, .r16Float)
        filters.minimum(size: plan.kernelSize).encode(commandBuffer: commandBuffer, sourceTexture: guideMask, destinationTexture: lowerLimit)
        filters.maximum(size: plan.kernelSize).encode(commandBuffer: commandBuffer, sourceTexture: guideMask, destinationTexture: upperLimit)

        let refined = try borrow(image.width, image.height, .r16Float)
        try ComputeDispatch.encode(
            reconstructPipeline,
            textures: [image, blurredCoefficients, blurred[3], refined, lowerLimit, upperLimit],
            width: image.width,
            height: image.height,
            commandBuffer: commandBuffer
        )
        return refined
    }

    /// Grey morphology at radius `n` and `n + 1`, blended by the fractional part of the shift.
    private func encodeShift(
        mask: any MTLTexture,
        shift: Float,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        let distance = abs(shift)
        let radius = Int(distance)
        let fraction = distance - Float(radius)

        func morphology(radius: Int) throws -> any MTLTexture {
            guard radius > 0 else { return mask }
            let output = try borrow(mask.width, mask.height, .r16Float)
            let size = 2 * radius + 1
            let filter: MPSUnaryImageKernel = shift < 0 ? filters.minimum(size: size) : filters.maximum(size: size)
            filter.encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: output)
            return output
        }

        let lower = try morphology(radius: radius)
        guard fraction > 0.0001 else { return lower }
        let upper = try morphology(radius: radius + 1)
        let blended = try borrow(mask.width, mask.height, .r16Float)
        try ComputeDispatch.encode(
            blendPipeline,
            textures: [lower, upper, blended],
            parameter: fraction,
            width: mask.width,
            height: mask.height,
            commandBuffer: commandBuffer
        )
        return blended
    }
}
