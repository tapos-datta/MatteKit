import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

enum MaskFixtures {
    /// The GPU stores images and masks in half precision; references use the same rounded inputs.
    static func halfRounded(_ value: Float) -> Float {
        Float(Float16(value))
    }

    static func halfRounded(_ color: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(halfRounded(color.x), halfRounded(color.y), halfRounded(color.z))
    }

    /// A low-resolution mask like a segmentation model gives: block average by `factor`, then bilinear upscale.
    static func degraded(_ alpha: [Float], width: Int, height: Int, factor: Int) -> [Float] {
        let smallWidth = width / factor
        let smallHeight = height / factor
        var small = [Float](repeating: 0, count: smallWidth * smallHeight)
        for y in 0..<smallHeight {
            for x in 0..<smallWidth {
                var sum: Float = 0
                for offsetY in 0..<factor {
                    for offsetX in 0..<factor {
                        sum += alpha[(y * factor + offsetY) * width + x * factor + offsetX]
                    }
                }
                small[y * smallWidth + x] = sum / Float(factor * factor)
            }
        }
        var output = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let sampleX = min(max((Float(x) + 0.5) / Float(factor) - 0.5, 0), Float(smallWidth - 1))
                let sampleY = min(max((Float(y) + 0.5) / Float(factor) - 0.5, 0), Float(smallHeight - 1))
                let x0 = Int(sampleX)
                let y0 = Int(sampleY)
                let x1 = min(x0 + 1, smallWidth - 1)
                let y1 = min(y0 + 1, smallHeight - 1)
                let weightX = sampleX - Float(x0)
                let weightY = sampleY - Float(y0)
                let top = small[y0 * smallWidth + x0] * (1 - weightX) + small[y0 * smallWidth + x1] * weightX
                let bottom = small[y1 * smallWidth + x0] * (1 - weightX) + small[y1 * smallWidth + x1] * weightX
                output[y * width + x] = top * (1 - weightY) + bottom * weightY
            }
        }
        return output
    }

    /// Alpha-weighted mean absolute error where 0.05 < true alpha < 0.95.
    static func bandError(_ estimate: [Float], truth: [Float]) -> Float {
        var error: Float = 0
        var count: Float = 0
        for (value, reference) in zip(estimate, truth) where reference > 0.05 && reference < 0.95 {
            error += abs(value - reference)
            count += 1
        }
        return error / max(count, 1)
    }

    static func makePixelBuffer(width: Int, height: Int, format: OSType, fill: (UnsafeMutableRawPointer, Int) -> Void) -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, format, nil, &pixelBuffer)
        let buffer = pixelBuffer!
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            fill(base.advanced(by: y * bytesPerRow), width)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// Alpha channel of a refined result, first element top-left.
    static func outputAlpha(_ image: CIImage) -> [Float] {
        Readback.linearPremultipliedPixels(image).map(\.w)
    }
}
