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
    private let pullFromImagePipeline: any MTLComputePipelineState
    private let pullDownPipeline: any MTLComputePipelineState
    private let pushUpPipeline: any MTLComputePipelineState
    private let trustPipeline: any MTLComputePipelineState
    private let compositePipeline: any MTLComputePipelineState
    private let compositeWithForegroundPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary, filters: FilterCache) throws {
        self.filters = filters
        pullFromImagePipeline = try ComputeDispatch.makePipeline(named: "pullFromImage", library: library, device: device)
        pullDownPipeline = try ComputeDispatch.makePipeline(named: "pullDown", library: library, device: device)
        pushUpPipeline = try ComputeDispatch.makePipeline(named: "pushUp", library: library, device: device)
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

    /// Sizes of the pull-push levels below full resolution, from half size down to 1 × 1.
    static func levelSizes(width: Int, height: Int) -> [(width: Int, height: Int)] {
        var sizes: [(width: Int, height: Int)] = []
        var levelWidth = width
        var levelHeight = height
        while levelWidth > 1 || levelHeight > 1 {
            levelWidth = (levelWidth + 1) / 2
            levelHeight = (levelHeight + 1) / 2
            sizes.append((levelWidth, levelHeight))
        }
        return sizes
    }

    func encode(
        image: any MTLTexture,
        mask: any MTLTexture,
        output: any MTLTexture,
        foreground: (any MTLTexture)?,
        protectsSubject: Bool,
        commandBuffer: any MTLCommandBuffer,
        borrow: (Int, Int, MTLPixelFormat) throws -> any MTLTexture
    ) throws {
        let width = image.width
        let height = image.height

        let minimumMask = try borrow(width, height, .r16Float)
        let maximumMask = try borrow(width, height, .r16Float)
        filters.minimum(size: Self.seedWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: minimumMask)
        filters.maximum(size: Self.seedWindow).encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: maximumMask)

        // A 1 × 1 image has no level below it; its only pixel is a seed or nothing is filled.
        let sizes = Self.levelSizes(width: width, height: height)
        var seeds: [(subject: any MTLTexture, background: any MTLTexture)] = []
        for (index, size) in sizes.enumerated() {
            let subject = try borrow(size.width, size.height, .rgba16Float)
            let background = try borrow(size.width, size.height, .rgba16Float)
            if index == 0 {
                try ComputeDispatch.encode(
                    pullFromImagePipeline,
                    textures: [image, minimumMask, maximumMask, subject, background],
                    width: size.width,
                    height: size.height,
                    commandBuffer: commandBuffer
                )
            } else {
                try ComputeDispatch.encode(
                    pullDownPipeline,
                    textures: [seeds[index - 1].subject, seeds[index - 1].background, subject, background],
                    width: size.width,
                    height: size.height,
                    commandBuffer: commandBuffer
                )
            }
            seeds.append((subject, background))
        }

        var filled: (subject: any MTLTexture, background: any MTLTexture)?
        for index in sizes.indices.reversed() {
            let size = sizes[index]
            let subject = try borrow(size.width, size.height, .rgba16Float)
            let background = try borrow(size.width, size.height, .rgba16Float)
            let coarse = filled ?? seeds[index]
            try ComputeDispatch.encode(
                pushUpPipeline,
                textures: [seeds[index].subject, seeds[index].background, coarse.subject, coarse.background, subject, background],
                parameter: filled == nil ? 1.0 : 0.0,
                width: size.width,
                height: size.height,
                commandBuffer: commandBuffer
            )
            filled = (subject, background)
        }
        // Without levels the full-size kernels sample an empty 1 × 1 fill.
        let fill = try filled ?? {
            let subject = try borrow(1, 1, .rgba16Float)
            let background = try borrow(1, 1, .rgba16Float)
            try ComputeDispatch.encode(
                pullFromImagePipeline,
                textures: [image, minimumMask, maximumMask, subject, background],
                width: 1,
                height: 1,
                commandBuffer: commandBuffer
            )
            return (subject, background)
        }()

        let trust = try borrow(width, height, .r16Float)
        try ComputeDispatch.encode(
            trustPipeline,
            textures: [image, minimumMask, maximumMask, fill.subject, fill.background, trust],
            width: width,
            height: height,
            commandBuffer: commandBuffer
        )
        let blurredTrust = try borrow(width, height, .r16Float)
        filters.clampedBox(size: Self.trustWindow).encode(commandBuffer: commandBuffer, sourceTexture: trust, destinationTexture: blurredTrust)

        var textures = [image, mask, minimumMask, maximumMask, fill.subject, fill.background, blurredTrust, output]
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
