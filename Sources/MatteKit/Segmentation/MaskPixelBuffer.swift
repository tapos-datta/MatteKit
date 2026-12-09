import CoreImage
import CoreVideo

/// Turns mask pixel buffers, such as Vision masks, into mask images.
enum MaskPixelBuffer {
    /// Single-channel formats, which `maximumValue` can scan.
    static let supportedFormats: Set<OSType> = [
        kCVPixelFormatType_OneComponent8,
        kCVPixelFormatType_OneComponent16Half,
        kCVPixelFormatType_OneComponent32Float,
    ]

    /// Formats that `makeImage` accepts. A 32BGRA mask is read by its red channel, like a mask file.
    static let imageFormats = supportedFormats.union([kCVPixelFormatType_32BGRA])

    /// The buffer values are mask values, not colors. Reading them untagged and then matching from sRGB makes
    /// them follow the same stored-value convention as mask files.
    static func makeImage(_ pixelBuffer: CVPixelBuffer) throws -> CIImage {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard imageFormats.contains(format) else {
            throw MatteError.unsupportedPixelFormat(format)
        }
        let raw = CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: NSNull()])
        return raw.matchedToWorkingSpace(from: ColorPipeline.maskColorSpace) ?? raw
    }

    /// Largest value in the buffer, from 0 to 1. Used to detect an empty person mask.
    static func maximumValue(_ pixelBuffer: CVPixelBuffer) throws -> Float {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard supportedFormats.contains(format) else {
            throw MatteError.unsupportedPixelFormat(format)
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return 0.0 }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var maximum: Float = 0.0
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let value: Float
                switch format {
                case kCVPixelFormatType_OneComponent8:
                    value = Float(row.load(fromByteOffset: x, as: UInt8.self)) / 255.0
                case kCVPixelFormatType_OneComponent16Half:
                    value = Float(row.load(fromByteOffset: x * 2, as: Float16.self))
                default:
                    value = row.load(fromByteOffset: x * 4, as: Float.self)
                }
                maximum = max(maximum, value)
            }
        }
        return maximum
    }
}
