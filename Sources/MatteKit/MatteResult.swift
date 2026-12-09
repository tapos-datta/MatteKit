import CoreGraphics
import CoreImage
import Foundation

/// The refined cutout.
public struct MatteResult: Sendable {
    /// The refined RGBA image, with the same extent as the input image.
    ///
    /// Like every `CIImage`, it is premultiplied inside Core Image. `alphaFormat` applies when you read pixels
    /// with `cgImage()`.
    public let image: CIImage

    /// The final mask: the input mask after refinement, shift and feather, aligned to the image extent.
    ///
    /// It is gray with alpha 1. Rendered in sRGB, it gives the stored mask values, the same convention as the
    /// input mask.
    public let mask: CIImage

    /// Decontaminated foreground colors with alpha 1, or `nil` unless `MatteConfiguration.outputsForeground`
    /// is true. Use it to composite again with a different alpha.
    public let foreground: CIImage?

    /// Color space of the input image. `cgImage()` and `pngData()` use it.
    public let colorSpace: CGColorSpace

    /// Alpha representation of `cgImage()`.
    public let alphaFormat: AlphaFormat

    let colorPipeline: ColorPipeline

    /// Renders the cutout into an 8-bit RGBA image in `colorSpace`, with `alphaFormat` alpha.
    public func cgImage() throws -> CGImage {
        try colorPipeline.makeCGImage(from: image, colorSpace: colorSpace, alphaFormat: alphaFormat)
    }

    /// Encodes the cutout as PNG. PNG stores straight alpha, so `alphaFormat` does not apply.
    public func pngData() throws -> Data {
        let straightImage = try colorPipeline.makeCGImage(from: image, colorSpace: colorSpace, alphaFormat: .straight)
        return try colorPipeline.makePNGData(from: straightImage)
    }
}
