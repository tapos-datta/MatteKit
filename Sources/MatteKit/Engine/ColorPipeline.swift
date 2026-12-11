import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Image and mask after validation, moved to the origin so that texture pixels map to image pixels one to one.
struct PreparedInput {
    let image: CIImage
    let alignedMask: CIImage
    let width: Int
    let height: Int
    let origin: CGPoint
    let outputColorSpace: CGColorSpace
    /// Color space in which the mask render returns the mask's stored values.
    let maskColorSpace: CGColorSpace
}

/// Converts between Core Image and the linear GPU textures of the engine.
///
/// `CIContext` is documented as thread-safe, so results on any thread can share this object.
final class ColorPipeline: @unchecked Sendable {
    /// The compositing equation `I = αF + (1 − α)B` holds only in linear light. Linear Display P3 covers both
    /// sRGB and P3 sources inside 0...1, so clamping the foreground estimate does not clip wide-gamut colors.
    static let processingColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    /// Masks are data, not color. Rendering the mask in sRGB returns the stored values of a mask that is
    /// tagged sRGB, gray gamma 2.2 or untagged, which covers PNG files and Vision pixel buffers.
    static let maskColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let linearMaskColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!

    /// The color space that returns the stored values of `mask`. Core Image converts a tagged image into its
    /// working space, so rendering back into the image's own space undoes that. A render needs an RGB space:
    /// a linear gray mask uses linear sRGB, a gamma gray mask sRGB. An untagged mask stays in sRGB.
    static func maskRenderColorSpace(for mask: CIImage) -> CGColorSpace {
        guard let colorSpace = mask.colorSpace else { return maskColorSpace }
        switch colorSpace.model {
        case .rgb:
            return colorSpace
        case .monochrome:
            let isLinear = CGColorSpaceCreateLinearized(colorSpace).map { CFEqual($0, colorSpace) } ?? false
            return isLinear ? linearMaskColorSpace : maskColorSpace
        default:
            return maskColorSpace
        }
    }

    let context: CIContext

    init(commandQueue: any MTLCommandQueue) {
        context = CIContext(
            mtlCommandQueue: commandQueue,
            options: [
                .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false,
            ]
        )
    }

    func prepare(image: CIImage, mask: CIImage, maximumSide: Int) throws -> PreparedInput {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { throw MatteError.invalidImage }
        let integralExtent = extent.integral
        let width = Int(integralExtent.width)
        let height = Int(integralExtent.height)
        guard width <= maximumSide, height <= maximumSide else { throw MatteError.invalidImage }

        let toOrigin = CGAffineTransform(translationX: -integralExtent.minX, y: -integralExtent.minY)
        // The image's alpha is not part of the input: the mask is the matte. Core Image keeps colors
        // premultiplied, and setting alpha to 1 alone would keep a half-transparent pixel half as bright, so
        // the colors are unpremultiplied first. A pixel with alpha 0 has no color left and stays black.
        let imageAtOrigin = image.unpremultiplyingAlpha().settingAlphaOne(in: extent).transformed(by: toOrigin)
        let targetExtent = CGRect(x: 0, y: 0, width: width, height: height)

        let alignedMask: CIImage
        if mask.extent.isInfinite {
            alignedMask = mask.transformed(by: toOrigin).cropped(to: targetExtent)
        } else {
            let maskExtent = mask.extent
            guard !maskExtent.isEmpty else { throw MatteError.invalidMask }
            let scale = CGAffineTransform(translationX: -maskExtent.minX, y: -maskExtent.minY)
                .concatenating(CGAffineTransform(
                    scaleX: CGFloat(width) / maskExtent.width,
                    y: CGFloat(height) / maskExtent.height
                ))
            // Clamping first stops the bilinear sampler from fading the mask edge toward transparent.
            alignedMask = mask.clampedToExtent()
                .samplingLinear()
                .transformed(by: scale)
                .cropped(to: targetExtent)
        }

        return PreparedInput(
            image: imageAtOrigin,
            alignedMask: alignedMask,
            width: width,
            height: height,
            origin: integralExtent.origin,
            outputColorSpace: Self.outputColorSpace(for: image),
            maskColorSpace: Self.maskRenderColorSpace(for: mask)
        )
    }

    func encodeImage(_ input: PreparedInput, into texture: any MTLTexture, commandBuffer: any MTLCommandBuffer) {
        context.render(
            input.image,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: CGRect(x: 0, y: 0, width: input.width, height: input.height),
            colorSpace: Self.processingColorSpace
        )
    }

    /// Renders the mask into `texture` in its stored values. Into an `rgba16Float` texture the render keeps
    /// all four channels, premultiplied, so a later step can read red or alpha; into an `r16Float` texture it
    /// keeps red only, which suits masks without alpha.
    func encodeMask(_ input: PreparedInput, into texture: any MTLTexture, commandBuffer: any MTLCommandBuffer) {
        context.render(
            input.alignedMask,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: CGRect(x: 0, y: 0, width: input.width, height: input.height),
            colorSpace: input.maskColorSpace
        )
    }

    func makeOutputImage(from texture: any MTLTexture, origin: CGPoint) -> CIImage {
        // Core Image writes and reads Metal textures with the same row order, so the round trip needs no flip.
        let image = CIImage(mtlTexture: texture, options: [.colorSpace: Self.processingColorSpace])
            ?? CIImage.empty()
        return image.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// Gray image of the output alpha. The output alpha is the final mask, so the result needs no extra
    /// texture. Alpha is not color managed; matching from sRGB makes an sRGB render return the stored alpha,
    /// the same convention as the input mask.
    func makeMaskImage(from output: CIImage) -> CIImage {
        let alphaVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let gray = output.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": alphaVector,
            "inputGVector": alphaVector,
            "inputBVector": alphaVector,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        // The alpha bias makes pixels outside the image opaque, so the extent must be cropped back.
        let cropped = gray.cropped(to: output.extent)
        return cropped.matchedToWorkingSpace(from: Self.maskColorSpace) ?? cropped
    }

    /// Rows that `makeCGImage` renders at a time. Core Image keeps render buffers of the bounds it is asked
    /// for, so one full-size float render of a 24 MP image holds more than 500 MB after it returns. A band of
    /// 256 rows of a 6000-pixel-wide image needs about 24 MB.
    static let exportBandRows = 256

    func makeCGImage(from image: CIImage, colorSpace: CGColorSpace, alphaFormat: AlphaFormat) throws -> CGImage {
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 0, height > 0 else { throw MatteError.outputCreationFailed }

        let byteRowBytes = width * 4
        // The data provider takes this buffer without a copy and frees it with the image.
        guard let bytePixels = malloc(byteRowBytes * height) else { throw MatteError.outputCreationFailed }

        // Render in float so that unpremultiplying low-alpha edge pixels does not amplify 8-bit rounding.
        let floatRowBytes = width * 4 * MemoryLayout<Float>.size
        let bandRows = min(Self.exportBandRows, height)
        var floatPixels = [Float](repeating: 0, count: width * bandRows * 4)
        var conversionError = vImage_Error(kvImageNoError)
        var firstRow = 0
        while firstRow < height, conversionError == kvImageNoError {
            let rows = min(bandRows, height - firstRow)
            // The bitmap starts with the top row, and Core Image counts rows up from the bottom.
            let bandBounds = CGRect(
                x: extent.minX,
                y: extent.maxY - CGFloat(firstRow + rows),
                width: CGFloat(width),
                height: CGFloat(rows)
            )
            conversionError = floatPixels.withUnsafeMutableBytes { floatBuffer in
                context.render(
                    image,
                    toBitmap: floatBuffer.baseAddress!,
                    rowBytes: floatRowBytes,
                    bounds: bandBounds,
                    format: .RGBAf,
                    colorSpace: colorSpace
                )
                var source = vImage_Buffer(
                    data: floatBuffer.baseAddress,
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width),
                    rowBytes: floatRowBytes
                )
                if alphaFormat == .straight {
                    let unpremultiplyError = vImageUnpremultiplyData_RGBAFFFF(&source, &source, vImage_Flags(kvImageNoFlags))
                    if unpremultiplyError != kvImageNoError { return unpremultiplyError }
                }
                // Treat the interleaved RGBA rows as one plane that is four times wider.
                var planarSource = vImage_Buffer(
                    data: floatBuffer.baseAddress,
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width * 4),
                    rowBytes: floatRowBytes
                )
                var planarDestination = vImage_Buffer(
                    data: bytePixels + firstRow * byteRowBytes,
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width * 4),
                    rowBytes: byteRowBytes
                )
                return vImageConvert_PlanarFtoPlanar8(&planarSource, &planarDestination, 1.0, 0.0, vImage_Flags(kvImageNoFlags))
            }
            firstRow += rows
        }
        guard
            conversionError == kvImageNoError,
            let provider = CGDataProvider(
                dataInfo: nil,
                data: bytePixels,
                size: byteRowBytes * height,
                releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
            )
        else {
            free(bytePixels)
            throw MatteError.outputCreationFailed
        }

        let alphaInfo: CGImageAlphaInfo = alphaFormat == .straight ? .last : .premultipliedLast
        // Once the provider exists it owns the buffer, so a failure here must not free it again.
        guard
            let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: byteRowBytes,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else {
            throw MatteError.outputCreationFailed
        }
        return cgImage
    }

    /// Writes `image` into a 32BGRA pixel buffer and waits until the GPU is done.
    ///
    /// The context renders on the engine's command queue, so the render starts after every command buffer
    /// that was committed before it.
    func render(
        _ image: CIImage,
        to pixelBuffer: CVPixelBuffer,
        colorSpace: CGColorSpace,
        alphaFormat: AlphaFormat
    ) throws {
        let destination = CIRenderDestination(pixelBuffer: pixelBuffer)
        destination.colorSpace = colorSpace
        destination.alphaMode = alphaFormat == .straight ? .unpremultiplied : .premultiplied
        do {
            try context.startTask(toRender: image, to: destination).waitUntilCompleted()
        } catch {
            throw MatteError.commandBufferFailed(error.localizedDescription)
        }
    }

    func makePNGData(from cgImage: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw MatteError.outputCreationFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { throw MatteError.outputCreationFailed }
        return data as Data
    }

    /// The output keeps the source color space. Gray and other non-RGB spaces cannot hold an RGBA cutout,
    /// so they fall back to sRGB.
    static func outputColorSpace(for image: CIImage) -> CGColorSpace {
        if let colorSpace = image.colorSpace, colorSpace.model == .rgb {
            return colorSpace
        }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}
