import Foundation

/// Plain CPU grey morphology with a square window and clamped edges, blended for fractional shifts.
enum MorphologyReference {
    static func shift(_ mask: [Float], width: Int, height: Int, shift: Float) -> [Float] {
        let distance = abs(shift)
        let radius = Int(distance)
        let fraction = distance - Float(radius)
        let useMinimum = shift < 0
        let lower = extreme(mask, width: width, height: height, radius: radius, useMinimum: useMinimum)
        guard fraction > 0.0001 else { return lower }
        let upper = extreme(mask, width: width, height: height, radius: radius + 1, useMinimum: useMinimum)
        return zip(lower, upper).map { $0 + ($1 - $0) * fraction }
    }

    static func extreme(_ mask: [Float], width: Int, height: Int, radius: Int, useMinimum: Bool) -> [Float] {
        guard radius > 0 else { return mask }
        var output = [Float](repeating: 0, count: mask.count)
        for y in 0..<height {
            for x in 0..<width {
                var value = mask[y * width + x]
                for offsetY in -radius...radius {
                    for offsetX in -radius...radius {
                        let sampleX = min(max(x + offsetX, 0), width - 1)
                        let sampleY = min(max(y + offsetY, 0), height - 1)
                        let sample = mask[sampleY * width + sampleX]
                        value = useMinimum ? min(value, sample) : max(value, sample)
                    }
                }
                output[y * width + x] = value
            }
        }
        return output
    }

    /// The same square window as `extreme`, computed as a row pass and a column pass. Equal results, but
    /// fast enough for photo-sized masks.
    static func extremeSeparable(_ mask: [Float], width: Int, height: Int, radius: Int, useMinimum: Bool) -> [Float] {
        guard radius > 0 else { return mask }
        func pick(_ left: Float, _ right: Float) -> Float { useMinimum ? min(left, right) : max(left, right) }
        var rows = [Float](repeating: 0, count: mask.count)
        for y in 0..<height {
            for x in 0..<width {
                var value = mask[y * width + x]
                for sampleX in max(0, x - radius)...min(width - 1, x + radius) {
                    value = pick(value, mask[y * width + sampleX])
                }
                rows[y * width + x] = value
            }
        }
        var output = [Float](repeating: 0, count: mask.count)
        for y in 0..<height {
            for x in 0..<width {
                var value = rows[y * width + x]
                for sampleY in max(0, y - radius)...min(height - 1, y + radius) {
                    value = pick(value, rows[sampleY * width + x])
                }
                output[y * width + x] = value
            }
        }
        return output
    }
}

