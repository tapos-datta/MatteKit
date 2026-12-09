import Foundation

/// Plain CPU implementation of two-pass Blur-Fusion, written directly from the paper's equations.
///
/// It uses the same zero-padded box blur as the GPU engine, so the two must agree everywhere, borders included.
enum BlurFusionReference {
    static let epsilon: Float = 1e-5

    /// Returns the premultiplied cutout `(F·α, α)` for each pixel. Colors are estimated with `α^colorExponent`;
    /// the cutout keeps `α` itself.
    static func estimate(
        color: [SIMD3<Float>],
        alpha maskAlpha: [Float],
        width: Int,
        height: Int,
        largeKernel: Int,
        smallKernel: Int,
        colorExponent: Float = 1.0
    ) -> [SIMD4<Float>] {
        let pixelCount = width * height
        let alpha = maskAlpha.map { pow(clamp($0), colorExponent) }
        var weightedForeground = [SIMD4<Float>](repeating: .zero, count: pixelCount)
        var weightedBackground = [SIMD4<Float>](repeating: .zero, count: pixelCount)
        for index in 0..<pixelCount {
            let pixelAlpha = clamp(alpha[index])
            weightedForeground[index] = SIMD4(color[index] * pixelAlpha, pixelAlpha)
            weightedBackground[index] = SIMD4(color[index] * (1 - pixelAlpha), 1 - pixelAlpha)
        }

        var blurredForeground = boxBlur(weightedForeground, width: width, height: height, kernel: largeKernel)
        var blurredBackground = boxBlur(weightedBackground, width: width, height: height, kernel: largeKernel)
        for index in 0..<pixelCount {
            let pixelAlpha = clamp(alpha[index])
            let (foreground, meanBackground) = fuse(
                color: color[index],
                alpha: pixelAlpha,
                blurredForeground: blurredForeground[index],
                blurredBackground: blurredBackground[index]
            )
            weightedForeground[index] = SIMD4(foreground * pixelAlpha, pixelAlpha)
            weightedBackground[index] = SIMD4(meanBackground * (1 - pixelAlpha), 1 - pixelAlpha)
        }

        blurredForeground = boxBlur(weightedForeground, width: width, height: height, kernel: smallKernel)
        blurredBackground = boxBlur(weightedBackground, width: width, height: height, kernel: smallKernel)
        var output = [SIMD4<Float>](repeating: .zero, count: pixelCount)
        for index in 0..<pixelCount {
            let pixelAlpha = clamp(alpha[index])
            let (foreground, _) = fuse(
                color: color[index],
                alpha: pixelAlpha,
                blurredForeground: blurredForeground[index],
                blurredBackground: blurredBackground[index]
            )
            let outputAlpha = clamp(maskAlpha[index])
            output[index] = SIMD4(foreground * outputAlpha, outputAlpha)
        }
        return output
    }

    private static func fuse(
        color: SIMD3<Float>,
        alpha: Float,
        blurredForeground: SIMD4<Float>,
        blurredBackground: SIMD4<Float>
    ) -> (foreground: SIMD3<Float>, meanBackground: SIMD3<Float>) {
        let meanForeground = SIMD3(blurredForeground.x, blurredForeground.y, blurredForeground.z) / (blurredForeground.w + epsilon)
        let meanBackground = SIMD3(blurredBackground.x, blurredBackground.y, blurredBackground.z) / (blurredBackground.w + epsilon)
        let residual = color - alpha * meanForeground - (1 - alpha) * meanBackground
        let foreground = (meanForeground + alpha * residual).clamped(lowerBound: .zero, upperBound: .one)
        return (foreground, meanBackground)
    }

    /// Separable box blur with zero padding. The normalization constant does not matter: callers divide
    /// a blurred color by its blurred weight.
    static func boxBlur(_ pixels: [SIMD4<Float>], width: Int, height: Int, kernel: Int) -> [SIMD4<Float>] {
        let radius = kernel / 2
        var horizontal = [SIMD4<Float>](repeating: .zero, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD4<Float>.zero
                for offset in -radius...radius {
                    let sampleX = x + offset
                    if sampleX >= 0, sampleX < width {
                        sum += pixels[y * width + sampleX]
                    }
                }
                horizontal[y * width + x] = sum / Float(kernel)
            }
        }
        var output = [SIMD4<Float>](repeating: .zero, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD4<Float>.zero
                for offset in -radius...radius {
                    let sampleY = y + offset
                    if sampleY >= 0, sampleY < height {
                        sum += horizontal[sampleY * width + x]
                    }
                }
                output[y * width + x] = sum / Float(kernel)
            }
        }
        return output
    }

    private static func clamp(_ value: Float) -> Float {
        min(max(value, 0), 1)
    }
}
