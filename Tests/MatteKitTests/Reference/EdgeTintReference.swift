import Foundation
@testable import MatteKit

/// Plain CPU implementation of the edge tint, step by step as the GPU encodes it.
enum EdgeTintReference {
    static let luminance = SIMD3<Float>(0.2289746, 0.6917385, 0.0792869)

    /// Returns the tinted straight colors. `colors` are the straight colors of the color estimation; `color`
    /// and `alpha` are the linear image and the mask, top row first.
    static func tint(
        colors: [SIMD3<Float>],
        color: [SIMD3<Float>],
        alpha maskAlpha: [Float],
        width: Int,
        height: Int,
        strength: Float,
        band: Int
    ) -> [SIMD3<Float>] {
        // The fill depends on row order (see ConsistentColorsReference), so this works bottom row first too.
        func flip<Element>(_ values: [Element]) -> [Element] {
            ConsistentColorsReference.flipped(values, width: width, height: height)
        }
        let mask = flip(maskAlpha).map { MaskFixtures.halfRounded(min(max($0, 0), 1)) }
        let image = flip(color).map { MaskFixtures.halfRounded($0) }
        let estimated = flip(colors)

        let coreMask = MorphologyReference.extreme(mask, width: width, height: height, radius: band, useMinimum: true)
        let clearMask = MorphologyReference.extreme(mask, width: width, height: height, radius: band, useMinimum: false)
        let isCore = coreMask.map { $0 >= ConsistentColorsReference.sureSubject }
        let fills = ConsistentColorsReference.pullPushFill(image: image, minimum: coreMask, maximum: clearMask, width: width, height: height)

        // Mix test of each pixel against the core color and the clear background color.
        let gate: [Float] = (0..<(width * height)).map { index in
            let core = fills[index].subject
            let clear = fills[index].background
            guard core.w > 0, clear.w > 0 else { return 1 }
            let coreColor = SIMD3(core.x, core.y, core.z)
            let clearColor = SIMD3(clear.x, clear.y, clear.z)
            let axis = coreColor - clearColor
            let axisLength = max((axis * axis).sum(), 1e-8)
            let coverage = min(max(((image[index] - clearColor) * axis).sum() / axisLength, 0), 1)
            let offLine = image[index] - (coverage * coreColor + (1 - coverage) * clearColor)
            let fit = 1 - ConsistentColorsReference.smoothstep(
                ConsistentColorsReference.fit.low, ConsistentColorsReference.fit.high, (offLine * offLine).sum() / axisLength)
            let separation = ConsistentColorsReference.smoothstep(
                ConsistentColorsReference.separation.low, ConsistentColorsReference.separation.high, (axis * axis).sum())
            return MaskFixtures.halfRounded(1 - separation * (1 - fit))
        }

        // With repeated borders: the brightest core pixel within band + 6 px, the core averaged over the band,
        // and the gate averaged over 5 × 5.
        func clampedIndex(_ x: Int, _ y: Int) -> Int {
            min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)
        }
        let brightnessRadius = band + EdgeTint.brightnessMargin
        let coreLuminance = image.map { MaskFixtures.halfRounded(($0 * luminance).sum()) }
        var brightest = [Float](repeating: -.infinity, count: width * height)
        var blurredCore = [Float](repeating: 0, count: width * height)
        var blurredGate = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                for dy in -brightnessRadius...brightnessRadius {
                    for dx in -brightnessRadius...brightnessRadius {
                        let sample = clampedIndex(x + dx, y + dy)
                        if isCore[sample] {
                            brightest[index] = max(brightest[index], coreLuminance[sample])
                        }
                    }
                }
                var coreSum: Float = 0
                for dy in -band...band {
                    for dx in -band...band {
                        coreSum += isCore[clampedIndex(x + dx, y + dy)] ? 1 : 0
                    }
                }
                blurredCore[index] = MaskFixtures.halfRounded(coreSum / Float((2 * band + 1) * (2 * band + 1)))
                var gateSum: Float = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        gateSum += gate[clampedIndex(x + dx, y + dy)]
                    }
                }
                blurredGate[index] = MaskFixtures.halfRounded(gateSum / 25)
            }
        }

        var output = estimated
        for index in output.indices {
            let base = estimated[index]
            let weight = strength * (1 - min(max(blurredCore[index], 0), 1)) * min(max(blurredGate[index], 0), 1)
            let core = fills[index].subject
            let coreColor = SIMD3(core.x, core.y, core.z)
            let coreValue = (coreColor * luminance).sum()
            guard weight > 0, core.w > 0, coreValue > 1e-4 else { continue }
            var target = (base * luminance).sum()
            if brightest[index].isFinite {
                target = min(target, brightest[index])
            }
            var tinted = coreColor * (target / coreValue)
            let peak = tinted.max()
            let limit = max(1, base.max())
            if peak > limit {
                tinted *= limit / peak
            }
            output[index] = base + (tinted - base) * weight
        }
        return flip(output)
    }
}
