import Metal
import MetalPerformanceShaders

/// Metal Performance Shaders kernels, created once per size and shared by every pipeline stage.
final class FilterCache {
    let bilinearScale: MPSImageBilinearScale

    private let device: any MTLDevice
    private var boxFilters: [Int: MPSImageBox] = [:]
    private var clampedBoxFilters: [Int: MPSImageBox] = [:]
    private var minimumFilters: [Int: MPSImageAreaMin] = [:]
    private var maximumFilters: [Int: MPSImageAreaMax] = [:]
    private var gaussianFilters: [UInt32: MPSImageGaussianBlur] = [:]

    init(device: any MTLDevice) {
        self.device = device
        bilinearScale = MPSImageBilinearScale(device: device)
    }

    /// Box filter with zero padding. Callers divide each blurred value by a blurred weight or count,
    /// so the padding cancels and border pixels average only the pixels inside the image.
    func box(size: Int) -> MPSImageBox {
        if let filter = boxFilters[size] {
            return filter
        }
        let filter = MPSImageBox(device: device, kernelWidth: size, kernelHeight: size)
        filter.edgeMode = .zero
        boxFilters[size] = filter
        return filter
    }

    /// Box filter that repeats the border pixels, for maps that are averaged without a weight.
    func clampedBox(size: Int) -> MPSImageBox {
        if let filter = clampedBoxFilters[size] {
            return filter
        }
        let filter = MPSImageBox(device: device, kernelWidth: size, kernelHeight: size)
        filter.edgeMode = .clamp
        clampedBoxFilters[size] = filter
        return filter
    }

    /// Square erosion. Clamped edges stop the image border from eating into the mask.
    func minimum(size: Int) -> MPSImageAreaMin {
        if let filter = minimumFilters[size] {
            return filter
        }
        let filter = MPSImageAreaMin(device: device, kernelWidth: size, kernelHeight: size)
        filter.edgeMode = .clamp
        minimumFilters[size] = filter
        return filter
    }

    /// Square dilation with clamped edges.
    func maximum(size: Int) -> MPSImageAreaMax {
        if let filter = maximumFilters[size] {
            return filter
        }
        let filter = MPSImageAreaMax(device: device, kernelWidth: size, kernelHeight: size)
        filter.edgeMode = .clamp
        maximumFilters[size] = filter
        return filter
    }

    func gaussian(sigma: Float) -> MPSImageGaussianBlur {
        if let filter = gaussianFilters[sigma.bitPattern] {
            return filter
        }
        let filter = MPSImageGaussianBlur(device: device, sigma: sigma)
        filter.edgeMode = .clamp
        gaussianFilters[sigma.bitPattern] = filter
        return filter
    }
}

/// Encodes one compute kernel over a width × height grid.
enum ComputeDispatch {
    static func encode(
        _ pipeline: any MTLComputePipelineState,
        textures: [any MTLTexture],
        parameter: Float? = nil,
        width: Int,
        height: Int,
        commandBuffer: any MTLCommandBuffer
    ) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MatteError.commandBufferFailed("The command buffer returned no compute encoder.")
        }
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() {
            encoder.setTexture(texture, index: index)
        }
        if var value = parameter {
            encoder.setBytes(&value, length: MemoryLayout<Float>.size, index: 0)
        }
        let threadWidth = pipeline.threadExecutionWidth
        let threadHeight = max(1, pipeline.maxTotalThreadsPerThreadgroup / threadWidth)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
        )
        encoder.endEncoding()
    }

    /// Function constants that choose whether a composite kernel also writes the foreground with alpha 1.
    static func foregroundConstants(writesForeground: Bool) -> MTLFunctionConstantValues {
        let constants = MTLFunctionConstantValues()
        var value = writesForeground
        constants.setConstantValue(&value, type: .bool, index: 0)
        return constants
    }

    static func makePipeline(
        named name: String,
        library: any MTLLibrary,
        device: any MTLDevice,
        constants: MTLFunctionConstantValues? = nil
    ) throws -> any MTLComputePipelineState {
        do {
            let function = try constants.map { try library.makeFunction(name: name, constantValues: $0) }
                ?? library.makeFunction(name: name)
            guard let function else {
                throw MatteError.shaderLibraryFailed("Kernel \(name) is missing.")
            }
            return try device.makeComputePipelineState(function: function)
        } catch let error as MatteError {
            throw error
        } catch {
            throw MatteError.shaderLibraryFailed("\(name): \(error.localizedDescription)")
        }
    }
}
