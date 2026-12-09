import Foundation

/// Plain CPU color guided filter (He, Sun and Tang), with the same zero-padded windows as the GPU:
/// every mean is a window sum divided by the number of pixels inside the image. The result is limited to
/// the eroded and dilated input mask, as on the GPU.
enum GuidedFilterReference {
    static func filter(
        color: [SIMD3<Float>],
        mask: [Float],
        width: Int,
        height: Int,
        radius: Int,
        epsilon: Float
    ) -> [Float] {
        let pixelCount = width * height
        var channels = [[Float]](repeating: [Float](repeating: 0, count: pixelCount), count: 14)
        for index in 0..<pixelCount {
            let c = color[index]
            let p = min(max(mask[index], 0), 1)
            let values: [Float] = [
                c.x, c.y, c.z, p,
                c.x * c.x, c.x * c.y, c.x * c.z, c.y * c.y,
                c.y * c.z, c.z * c.z, c.x * p, c.y * p,
                c.z * p, 1,
            ]
            for channel in 0..<14 {
                channels[channel][index] = values[channel]
            }
        }
        let sums = channels.map { boxSum($0, width: width, height: height, radius: radius) }

        var coefficients = [[Float]](repeating: [Float](repeating: 0, count: pixelCount), count: 4)
        for index in 0..<pixelCount {
            let count = sums[13][index]
            let mean = SIMD3(sums[0][index], sums[1][index], sums[2][index]) / count
            let meanMask = sums[3][index] / count
            let redRed = sums[4][index] / count - mean.x * mean.x + epsilon
            let redGreen = sums[5][index] / count - mean.x * mean.y
            let redBlue = sums[6][index] / count - mean.x * mean.z
            let greenGreen = sums[7][index] / count - mean.y * mean.y + epsilon
            let greenBlue = sums[8][index] / count - mean.y * mean.z
            let blueBlue = sums[9][index] / count - mean.z * mean.z + epsilon
            let covariance = SIMD3(sums[10][index], sums[11][index], sums[12][index]) / count - mean * meanMask

            let inverse00 = greenGreen * blueBlue - greenBlue * greenBlue
            let inverse01 = redBlue * greenBlue - redGreen * blueBlue
            let inverse02 = redGreen * greenBlue - redBlue * greenGreen
            let inverse11 = redRed * blueBlue - redBlue * redBlue
            let inverse12 = redBlue * redGreen - redRed * greenBlue
            let inverse22 = redRed * greenGreen - redGreen * redGreen
            let determinant = redRed * inverse00 + redGreen * inverse01 + redBlue * inverse02
            let slope = SIMD3(
                inverse00 * covariance.x + inverse01 * covariance.y + inverse02 * covariance.z,
                inverse01 * covariance.x + inverse11 * covariance.y + inverse12 * covariance.z,
                inverse02 * covariance.x + inverse12 * covariance.y + inverse22 * covariance.z
            ) / determinant
            coefficients[0][index] = slope.x
            coefficients[1][index] = slope.y
            coefficients[2][index] = slope.z
            coefficients[3][index] = meanMask - (slope * mean).sum()
        }

        let coefficientSums = coefficients.map { boxSum($0, width: width, height: height, radius: radius) }
        let lowerLimit = MorphologyReference.extremeSeparable(mask, width: width, height: height, radius: radius, useMinimum: true)
        let upperLimit = MorphologyReference.extremeSeparable(mask, width: width, height: height, radius: radius, useMinimum: false)
        var output = [Float](repeating: 0, count: pixelCount)
        for index in 0..<pixelCount {
            let count = sums[13][index]
            let slope = SIMD3(coefficientSums[0][index], coefficientSums[1][index], coefficientSums[2][index]) / count
            let offset = coefficientSums[3][index] / count
            let refined = min(max((slope * color[index]).sum() + offset, lowerLimit[index]), upperLimit[index])
            output[index] = min(max(refined, 0), 1)
        }
        return output
    }

    /// Separable window sum with zero padding.
    static func boxSum(_ values: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var horizontal = [Float](repeating: 0, count: values.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for sampleX in max(0, x - radius)...min(width - 1, x + radius) {
                    sum += values[y * width + sampleX]
                }
                horizontal[y * width + x] = sum
            }
        }
        var output = [Float](repeating: 0, count: values.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for sampleY in max(0, y - radius)...min(height - 1, y + radius) {
                    sum += horizontal[sampleY * width + x]
                }
                output[y * width + x] = sum
            }
        }
        return output
    }
}
