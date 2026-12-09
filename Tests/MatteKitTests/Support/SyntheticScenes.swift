import CoreGraphics
import CoreImage
import Foundation

/// A linear scene with known foreground, background and alpha: `I = αF + (1 − α)B`.
struct SyntheticScene {
    let width: Int
    let height: Int
    let foreground: [SIMD3<Float>]
    let background: [SIMD3<Float>]
    let alpha: [Float]

    var composite: [SIMD3<Float>] {
        (0..<width * height).map { index in
            alpha[index] * foreground[index] + (1 - alpha[index]) * background[index]
        }
    }
}

enum BackgroundKind {
    case greenScreen
    case smoothTexture
}

enum SceneFactory {
    static let linearColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Soft disk with hair-like strands that leave the disk, over a known background.
    static func subjectWithStrands(width: Int, height: Int, background kind: BackgroundKind) -> SyntheticScene {
        var foreground = [SIMD3<Float>]()
        var background = [SIMD3<Float>]()
        var alpha = [Float]()
        let centerX = Float(width) / 2
        let centerY = Float(height) / 2
        let radius = Float(min(width, height)) * 0.28
        let strandLength = Float(min(width, height)) * 0.15
        let strandCount = 24

        for y in 0..<height {
            for x in 0..<width {
                let pointX = Float(x) + 0.5
                let pointY = Float(y) + 0.5
                foreground.append(SIMD3(
                    0.15 + 0.7 * pointX / Float(width),
                    0.25 + 0.25 * (1 + sin(pointY * 0.05)),
                    0.8 - 0.6 * pointY / Float(height)
                ))
                switch kind {
                case .greenScreen:
                    background.append(SIMD3(0.05, 0.85, 0.1))
                case .smoothTexture:
                    background.append(SIMD3(
                        0.1 + 0.15 * (1 + sin(pointX * 0.07)),
                        0.6 + 0.2 * cos(pointY * 0.05),
                        0.2
                    ))
                }

                let deltaX = pointX - centerX
                let deltaY = pointY - centerY
                let distance = (deltaX * deltaX + deltaY * deltaY).squareRoot()
                let diskAlpha = min(max((radius - distance) / 6 + 0.5, 0), 1)

                var strandAlpha: Float = 0
                let angle = atan2(deltaY, deltaX)
                let strandSpacing = 2 * Float.pi / Float(strandCount)
                let nearestStrandAngle = (angle / strandSpacing).rounded() * strandSpacing
                let alongStrand = distance - radius
                if alongStrand > 0, alongStrand < strandLength {
                    let acrossStrand = abs(distance * sin(angle - nearestStrandAngle))
                    let profile = max(0, 1 - acrossStrand / 1.5)
                    strandAlpha = 0.6 * profile * (1 - alongStrand / strandLength)
                }
                alpha.append(max(diskAlpha, strandAlpha))
            }
        }
        return SyntheticScene(width: width, height: height, foreground: foreground, background: background, alpha: alpha)
    }

    /// Linear color image. The first array element is the top-left pixel.
    static func makeImage(_ color: [SIMD3<Float>], width: Int, height: Int) -> CIImage {
        var floats = [Float]()
        floats.reserveCapacity(width * height * 4)
        for pixel in color {
            floats.append(contentsOf: [pixel.x, pixel.y, pixel.z, 1])
        }
        return CIImage(
            bitmapData: floats.withUnsafeBytes { Data($0) },
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: linearColorSpace
        )
    }

    /// Mask image whose stored values are `alpha`, tagged sRGB like a typical mask file.
    static func makeMask(_ alpha: [Float], width: Int, height: Int) -> CIImage {
        var floats = [Float]()
        floats.reserveCapacity(width * height * 4)
        for value in alpha {
            floats.append(contentsOf: [value, value, value, 1])
        }
        return CIImage(
            bitmapData: floats.withUnsafeBytes { Data($0) },
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: sRGB
        )
    }

    /// 8-bit RGBA `CGImage`; `pixel` returns the color for each (x, y) with y = 0 at the top.
    static func makeCGImage(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace = sRGB,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                let (red, green, blue) = pixel(x, y)
                bytes.append(contentsOf: [red, green, blue, 255])
            }
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    /// 8-bit gray `CGImage` in gray gamma 2.2, the usual space of grayscale PNG masks.
    static func makeGrayMask(width: Int, height: Int, value: (Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                bytes.append(value(x, y))
            }
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }
}

enum Readback {
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .workingFormat: CIFormat.RGBAf,
        .cacheIntermediates: false,
    ])

    /// Premultiplied linear pixels, first element top-left, matching `SceneFactory.makeImage`.
    static func linearPremultipliedPixels(_ image: CIImage) -> [SIMD4<Float>] {
        let extent = image.extent
        let width = Int(extent.width)
        let height = Int(extent.height)
        var floats = [Float](repeating: 0, count: width * height * 4)
        floats.withUnsafeMutableBytes { buffer in
            context.render(
                image,
                toBitmap: buffer.baseAddress!,
                rowBytes: width * 16,
                bounds: extent,
                format: .RGBAf,
                colorSpace: SceneFactory.linearColorSpace
            )
        }
        return stride(from: 0, to: floats.count, by: 4).map {
            SIMD4(floats[$0], floats[$0 + 1], floats[$0 + 2], floats[$0 + 3])
        }
    }

    /// Raw RGBA bytes of an 8-bit RGBA `CGImage` made by `MatteResult.cgImage()`, row 0 at the top.
    static func bytes(of cgImage: CGImage) -> [UInt8] {
        let data = cgImage.dataProvider!.data! as Data
        var bytes = [UInt8]()
        for y in 0..<cgImage.height {
            let rowStart = y * cgImage.bytesPerRow
            bytes.append(contentsOf: data[rowStart..<(rowStart + cgImage.width * 4)])
        }
        return bytes
    }
}

/// Largest absolute component of `left − right`. The standard `abs` does not accept SIMD vectors.
func maximumAbsoluteDifference<Vector: SIMD>(_ left: Vector, _ right: Vector) -> Vector.Scalar
where Vector.Scalar: FloatingPoint {
    let difference = left - right
    return Swift.max(difference.max(), (-difference).max())
}
