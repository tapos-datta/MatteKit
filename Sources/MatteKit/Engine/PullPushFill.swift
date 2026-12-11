import Metal

/// Pull-push fill (Gortler et al., "The Lumigraph", 1996) of two seed sets at once: every pixel gets the
/// color of the nearest seeds of each set.
///
/// Seeds come from two masks. A pixel is a subject seed where `minimumMask` is at least 0.98 and a background
/// seed where `maximumMask` is at most 0.02. The pyramid starts at half resolution: the full-resolution seeds
/// and the last push step are computed inside the full-size kernels that read the fill, with `fillWith` and
/// `coarseSample` in the shader source.
final class PullPushFill {
    private let pullFromImagePipeline: any MTLComputePipelineState
    private let pullDownPipeline: any MTLComputePipelineState
    private let pushUpPipeline: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        pullFromImagePipeline = try ComputeDispatch.makePipeline(named: "pullFromImage", library: library, device: device)
        pullDownPipeline = try ComputeDispatch.makePipeline(named: "pullDown", library: library, device: device)
        pushUpPipeline = try ComputeDispatch.makePipeline(named: "pushUp", library: library, device: device)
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

    /// Returns the half-resolution fills. Each holds the color and, in alpha, whether any seed reached it.
    func encode(
        image: any MTLTexture,
        minimumMask: any MTLTexture,
        maximumMask: any MTLTexture,
        commandBuffer: any MTLCommandBuffer,
        borrow: (Int, Int, MTLPixelFormat) throws -> any MTLTexture
    ) throws -> (subject: any MTLTexture, background: any MTLTexture) {
        // A 1 × 1 image has no level below it; its only pixel is a seed or nothing is filled.
        let sizes = Self.levelSizes(width: image.width, height: image.height)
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
        if let filled {
            return filled
        }
        // Without levels the full-size kernels sample an empty 1 × 1 fill.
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
    }
}
