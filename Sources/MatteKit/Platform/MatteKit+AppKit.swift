#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit

extension MatteResult {
    /// The cutout as an `NSImage`, with `alphaFormat` alpha.
    public func nsImage() throws -> NSImage {
        let cgImage = try cgImage()
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
#endif
