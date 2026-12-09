import Metal

/// Reuses intermediate textures across refinements, so repeated calls at one size allocate nothing new.
final class TexturePool {
    private struct Key: Hashable {
        let width: Int
        let height: Int
        let pixelFormat: UInt
    }

    private let device: any MTLDevice
    private var availableTextures: [Key: [any MTLTexture]] = [:]
    private(set) var allocationCount = 0

    init(device: any MTLDevice) {
        self.device = device
    }

    func checkOut(width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> any MTLTexture {
        let key = Key(width: width, height: height, pixelFormat: pixelFormat.rawValue)
        if let texture = availableTextures[key]?.popLast() {
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        // Core Image may render into a texture with a render pass, so render target usage is included.
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MatteError.commandBufferFailed("Texture allocation failed (\(width)x\(height)).")
        }
        allocationCount += 1
        return texture
    }

    func checkIn(_ textures: [any MTLTexture]) {
        for texture in textures {
            let key = Key(width: texture.width, height: texture.height, pixelFormat: texture.pixelFormat.rawValue)
            availableTextures[key, default: []].append(texture)
        }
    }

    func purge() {
        availableTextures.removeAll()
    }
}
