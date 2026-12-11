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

/// The two masks of one refinement.
struct PreparedMasks {
    /// Alpha of the output: the input mask with the edits that the configuration asks for explicitly.
    let alpha: any MTLTexture
    /// Drives the color estimation and the edge tint: `alpha` with the inward feather. The same texture as
    /// `alpha` when the inward feather is off.
    let colors: any MTLTexture
}

/// Encodes the mask stages that run before foreground estimation. The antialias of hard steps, then the
/// optional guided filter, edge shift, feather and, for video, temporal smoothing give the output alpha; the
/// optional inward feather then gives the mask for colors only. A stage that is off encodes nothing.
///
/// A hard 0/1 mask, as from a drawing tool or a thresholded model, would show as a jagged line over a new
/// background, so its steps get a 0.8 px Gaussian. A graded mask is left exactly as given. The decision is
/// made for the whole mask on the GPU: a pixel test alone would also blur the fine strands of a precise matte.
///
/// The inward feather fades the edge by up to 24 px. As output alpha it would soften every edge of the cutout
/// and hide true edge detail, so it only tells the color stages which edge pixels are unsure.
final class MaskPreparation {
    typealias Borrow = (_ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> any MTLTexture

    private let filters: FilterCache
    private let statisticsPipeline: any MTLComputePipelineState
    private let coefficientsPipeline: any MTLComputePipelineState
    private let reconstructPipeline: any MTLComputePipelineState
    private let blendPipeline: any MTLComputePipelineState
    private let minimumPipeline: any MTLComputePipelineState
    private let antialiasPipeline: any MTLComputePipelineState
    private let hardStepStatisticsPipeline: any MTLComputePipelineState
    private let rowMean: MPSImageReduceRowMean
    private let columnMean: MPSImageReduceColumnMean
    private let selectChannelPipeline: any MTLComputePipelineState
    private let rowMinimum: MPSImageReduceRowMin
    private let columnMinimum: MPSImageReduceColumnMin
    private let temporalSmoothPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary, filters: FilterCache) throws {
        self.filters = filters
        statisticsPipeline = try ComputeDispatch.makePipeline(named: "guidedStatistics", library: library, device: device)
        coefficientsPipeline = try ComputeDispatch.makePipeline(named: "guidedCoefficients", library: library, device: device)
        reconstructPipeline = try ComputeDispatch.makePipeline(named: "guidedReconstruct", library: library, device: device)
        blendPipeline = try ComputeDispatch.makePipeline(named: "blendMasks", library: library, device: device)
        minimumPipeline = try ComputeDispatch.makePipeline(named: "minimumMasks", library: library, device: device)
        antialiasPipeline = try ComputeDispatch.makePipeline(named: "antialiasHardSteps", library: library, device: device)
        hardStepStatisticsPipeline = try ComputeDispatch.makePipeline(named: "hardStepStatistics", library: library, device: device)
        rowMean = MPSImageReduceRowMean(device: device)
        columnMean = MPSImageReduceColumnMean(device: device)
        selectChannelPipeline = try ComputeDispatch.makePipeline(named: "selectMaskChannel", library: library, device: device)
        rowMinimum = MPSImageReduceRowMin(device: device)
        columnMinimum = MPSImageReduceColumnMin(device: device)
        temporalSmoothPipeline = try ComputeDispatch.makePipeline(named: "temporalSmooth", library: library, device: device)
    }

    /// The alpha is `temporal.destination` for video, otherwise a borrowed texture.
    func encode(
        image: any MTLTexture,
        mask: any MTLTexture,
        configuration: MatteConfiguration,
        temporal: TemporalMask? = nil,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> PreparedMasks {
        var current = try encodeHardStepAntialias(mask: mask, commandBuffer: commandBuffer, borrow: borrow)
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

        let inwardWidth = configuration.resolvedInwardFeatherWidth(longSide: max(current.width, current.height))
        guard inwardWidth > 0.0 else { return PreparedMasks(alpha: current, colors: current) }
        let colors = try encodeInwardFeather(mask: current, width: inwardWidth, commandBuffer: commandBuffer, borrow: borrow)
        return PreparedMasks(alpha: current, colors: colors)
    }

    /// Reads the matte from the RGBA mask render: red or alpha, as `channel` says. `.automatic` needs the
    /// smallest alpha of the mask, which two reductions bring to one pixel without a CPU wait.
    func encodeChannel(
        rendered: any MTLTexture,
        channel: MaskChannel,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        let output = try borrow(rendered.width, rendered.height, .r16Float)
        var minimum = rendered
        let mode: Float
        switch channel {
        case .automatic:
            mode = 0.0
            let rowMinima = try borrow(1, rendered.height, .rgba16Float)
            minimum = try borrow(1, 1, .rgba16Float)
            rowMinimum.encode(commandBuffer: commandBuffer, sourceTexture: rendered, destinationTexture: rowMinima)
            columnMinimum.encode(commandBuffer: commandBuffer, sourceTexture: rowMinima, destinationTexture: minimum)
        case .red:
            mode = 1.0
        case .alpha:
            mode = 2.0
        }
        try ComputeDispatch.encode(
            selectChannelPipeline,
            textures: [rendered, minimum, output],
            parameter: mode,
            width: rendered.width,
            height: rendered.height,
            commandBuffer: commandBuffer
        )
        return output
    }

    /// Window that finds a hard step: wide enough to cover the reach of the 0.8 px Gaussian on both sides.
    static let hardStepWindow = 5

    private func encodeHardStepAntialias(
        mask: any MTLTexture,
        commandBuffer: any MTLCommandBuffer,
        borrow: Borrow
    ) throws -> any MTLTexture {
        let minimum = try borrow(mask.width, mask.height, .r16Float)
        let maximum = try borrow(mask.width, mask.height, .r16Float)
        let smoothed = try borrow(mask.width, mask.height, .r16Float)
        let output = try borrow(mask.width, mask.height, .r16Float)
        filters.minimum(size: Self.hardStepWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: minimum)
        filters.maximum(size: Self.hardStepWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: maximum)
        filters.gaussian(sigma: MatteConfiguration.inwardFeatherAntialiasSigma)
            .encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: smoothed)

        // Share of graded pixels near the edges, reduced to one pixel. 32-bit floats keep the mean of a large
        // image exact enough.
        let statistics = try borrow(mask.width, mask.height, .rg32Float)
        try ComputeDispatch.encode(
            hardStepStatisticsPipeline,
            textures: [mask, statistics],
            width: mask.width,
            height: mask.height,
            commandBuffer: commandBuffer
        )
        let rowMeans = try borrow(1, mask.height, .rg32Float)
        let meanStatistics = try borrow(1, 1, .rg32Float)
        rowMean.encode(commandBuffer: commandBuffer, sourceTexture: statistics, destinationTexture: rowMeans)
        columnMean.encode(commandBuffer: commandBuffer, sourceTexture: rowMeans, destinationTexture: meanStatistics)

        try ComputeDispatch.encode(
            antialiasPipeline,
            textures: [mask, minimum, maximum, smoothed, meanStatistics, output],
            width: mask.width,
            height: mask.height,
            commandBuffer: commandBuffer
        )
        return output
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
