import Metal
import Testing
@testable import MatteKit

/// Runs `MaskPreparation` alone and reads back both masks, for stages whose result is internal, such as the
/// inward feather, which only the color stages see.
enum MaskPreparationHarness {
    struct Masks {
        let alpha: [Float]
        let colors: [Float]
    }

    /// `mask` is top row first and stays so: the stages tested here are symmetric.
    static func prepare(mask: [Float], width: Int, height: Int, configuration: MatteConfiguration) throws -> Masks {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library = try device.makeLibrary(source: MatteShaderSource.code, options: nil)
        let preparation = try MaskPreparation(device: device, library: library, filters: FilterCache(device: device))

        func makeTexture(_ textureWidth: Int, _ textureHeight: Int, _ format: MTLPixelFormat) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: textureWidth, height: textureHeight, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .shared
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let image = try makeTexture(width, height, .rgba16Float)
        let input = try makeTexture(width, height, .r16Float)
        var halves = mask.map { Float16(min(max($0, 0), 1)) }
        input.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: &halves, bytesPerRow: width * 2)

        let commandBuffer = try #require(queue.makeCommandBuffer())
        let masks = try preparation.encode(
            image: image,
            mask: input,
            configuration: configuration,
            commandBuffer: commandBuffer,
            borrow: makeTexture
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        func read(_ texture: any MTLTexture) -> [Float] {
            var values = [Float16](repeating: 0, count: width * height)
            texture.getBytes(&values, bytesPerRow: width * 2, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return values.map(Float.init)
        }
        return Masks(alpha: read(masks.alpha), colors: read(masks.colors))
    }
}
