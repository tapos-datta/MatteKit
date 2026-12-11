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

    /// Bytes held by textures that wait in the pool.
    var availableBytes: Int {
        availableTextures.values.joined().reduce(0) { $0 + $1.allocatedSize }
    }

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

    /// Returns the textures of one refinement and keeps only what that refinement used: for each size and
    /// format, as many textures as it returned, and none of the other sizes and formats.
    ///
    /// A pool that kept every size would hold the textures of each image size and large-pass scale ever used,
    /// which for a 24 MP photo adds hundreds of megabytes per extra size. The count matters too: after a
    /// refinement that needs five full-size textures, one that needs a single texture of that size would
    /// otherwise keep all five. Refinements with the same settings, such as video frames, still allocate
    /// nothing new. Concurrent refinements only lose reuse: textures that are checked out are never touched here.
    func checkIn(_ textures: [any MTLTexture]) {
        var returnedCounts: [Key: Int] = [:]
        for texture in textures {
            let key = Key(width: texture.width, height: texture.height, pixelFormat: texture.pixelFormat.rawValue)
            availableTextures[key, default: []].append(texture)
            returnedCounts[key, default: 0] += 1
        }
        var kept: [Key: [any MTLTexture]] = [:]
        for (key, count) in returnedCounts {
            kept[key] = Array(availableTextures[key, default: []].suffix(count))
        }
        availableTextures = kept
    }

    func purge() {
        availableTextures.removeAll()
    }
}
