import Foundation

/// Plain CPU inward feather: Gaussian antialias, Gaussian spread with sigma = width / 2, then the minimum.
/// Both blurs clamp at the image border, as on the GPU.
enum InwardFeatherReference {
    static func feather(_ mask: [Float], width: Int, height: Int, featherWidth: Float, antialiasSigma: Float = 0.8) -> [Float] {
        let antialiased = gaussian(mask, width: width, height: height, sigma: antialiasSigma)
        let spread = gaussian(antialiased, width: width, height: height, sigma: featherWidth / 2)
        return zip(spread, antialiased).map { min($0, $1) }
    }

    /// Separable Gaussian, truncated at 4 sigma, with clamped (replicated) borders.
    static func gaussian(_ pixels: [Float], width: Int, height: Int, sigma: Float) -> [Float] {
        let radius = max(1, Int((4 * sigma).rounded(.up)))
        var weights = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let total = weights.reduce(0, +)
        weights = weights.map { $0 / total }
        var rows = [Float](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for (offset, weight) in zip(-radius...radius, weights) {
                    sum += weight * pixels[y * width + min(max(x + offset, 0), width - 1)]
                }
                rows[y * width + x] = sum
            }
        }
        var output = [Float](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for (offset, weight) in zip(-radius...radius, weights) {
                    sum += weight * rows[min(max(y + offset, 0), height - 1) * width + x]
                }
                output[y * width + x] = sum
            }
        }
        return output
    }
}
