import Foundation

/// Plain CPU implementation of consistent edge colors, step by step as the GPU encodes them.
///
/// Values that the GPU stores in half-precision textures are rounded to half precision here as well, so the
/// two agree closely.
enum ConsistentColorsReference {
    static let sureSubject: Float = 0.98
    static let sureBackground: Float = 0.02
    static let separation: (low: Float, high: Float) = (0.002, 0.02)
    static let fit: (low: Float, high: Float) = (0.1, 0.4)
    static let epsilon: Float = 1e-5

    private struct Level {
        let width: Int
        let height: Int
        var subject: [SIMD4<Float>]
        var background: [SIMD4<Float>]
    }

    /// Returns the premultiplied cutout `(F·α, α)`. `color` and `alpha` are the linear image and the mask,
    /// top row first.
    ///
    /// Core Image renders into Metal textures with the bottom row first, and the pyramid groups pixels in
    /// pairs from row 0, which differs at odd level sizes. So the reference works bottom row first as well.
    static func estimate(
        color: [SIMD3<Float>],
        alpha maskAlpha: [Float],
        width: Int,
        height: Int,
        protectsSubject: Bool
    ) -> [SIMD4<Float>] {
        let flippedOutput = estimateBottomRowFirst(
            color: flipped(color, width: width, height: height),
            alpha: flipped(maskAlpha, width: width, height: height),
            width: width,
            height: height,
            protectsSubject: protectsSubject
        )
        return flipped(flippedOutput, width: width, height: height)
    }

    static func flipped<Element>(_ values: [Element], width: Int, height: Int) -> [Element] {
        (0..<height).reversed().flatMap { row in values[(row * width)..<((row + 1) * width)] }
    }

    private static func estimateBottomRowFirst(
        color: [SIMD3<Float>],
        alpha maskAlpha: [Float],
        width: Int,
        height: Int,
        protectsSubject: Bool
    ) -> [SIMD4<Float>] {
        let mask = maskAlpha.map { MaskFixtures.halfRounded(min(max($0, 0), 1)) }
        let image = color.map { MaskFixtures.halfRounded($0) }
        let minimum = MorphologyReference.extreme(mask, width: width, height: height, radius: 2, useMinimum: true)
        let maximum = MorphologyReference.extreme(mask, width: width, height: height, radius: 2, useMinimum: false)

        let fills = pullPushFill(image: image, minimum: minimum, maximum: maximum, width: width, height: height)

        // Per-pixel terms at full resolution, the trust map and its 5 × 5 box with repeated borders.
        struct Terms {
            var subject: SIMD3<Float>
            var background: SIMD3<Float>
            var coverage: Float
            var trust: Float
        }
        var terms = [Terms]()
        terms.reserveCapacity(width * height)
        for index in 0..<(width * height) {
            let subject = fills[index].subject
            let background = fills[index].background
            let subjectColor = SIMD3(subject.x, subject.y, subject.z)
            let backgroundColor = SIMD3(background.x, background.y, background.z)
            let axis = subjectColor - backgroundColor
            let axisLength = max(dot(axis, axis), 1e-8)
            let coverage = min(max(dot(image[index] - backgroundColor, axis) / axisLength, 0), 1)
            let offLine = image[index] - (coverage * subjectColor + (1 - coverage) * backgroundColor)
            let fitValue = 1 - smoothstep(fit.low, fit.high, dot(offLine, offLine) / axisLength)
            let trust = smoothstep(separation.low, separation.high, dot(axis, axis)) * fitValue * subject.w * background.w
            terms.append(Terms(subject: subjectColor, background: backgroundColor, coverage: coverage, trust: MaskFixtures.halfRounded(trust)))
        }
        var blurredTrust = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        let sampleX = min(max(x + dx, 0), width - 1)
                        let sampleY = min(max(y + dy, 0), height - 1)
                        sum += terms[sampleY * width + sampleX].trust
                    }
                }
                blurredTrust[y * width + x] = sum / 25
            }
        }

        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        for index in 0..<(width * height) {
            let color = image[index]
            let alpha = mask[index]
            var result = color
            if minimum[index] < sureSubject {
                let term = terms[index]
                var coverage = term.coverage
                if protectsSubject, alpha < sureSubject {
                    coverage = max(coverage, alpha)
                }
                let estimate = term.subject + coverage * (color - coverage * term.subject - (1 - coverage) * term.background)
                let step = estimate - color
                var scale: Float = 1
                for channel in 0..<3 {
                    let upper = max(color[channel], 1)
                    let lower = min(color[channel], 0)
                    if step[channel] > 0 {
                        scale = min(scale, (upper - color[channel]) / step[channel])
                    } else if step[channel] < 0 {
                        scale = min(scale, (lower - color[channel]) / step[channel])
                    }
                }
                scale = max(scale, 0)
                let trust = min(max(blurredTrust[index], 0), 1)
                result = color + (step * scale) * trust
            }
            output[index] = SIMD4(result * alpha, alpha)
        }
        return output
    }

    /// Full-resolution pull-push fill of the subject seeds (`minimum` ≥ 0.98) and the background seeds
    /// (`maximum` ≤ 0.02), in the row order given, as the GPU computes it: half-precision levels from half
    /// size down to 1 × 1, then the last push step per pixel.
    static func pullPushFill(
        image: [SIMD3<Float>],
        minimum: [Float],
        maximum: [Float],
        width: Int,
        height: Int
    ) -> [(subject: SIMD4<Float>, background: SIMD4<Float>)] {
        func seeds(_ index: Int) -> (subject: SIMD4<Float>, background: SIMD4<Float>) {
            let subjectWeight: Float = minimum[index] >= sureSubject ? 1 : 0
            let backgroundWeight: Float = maximum[index] <= sureBackground ? 1 : 0
            return (SIMD4(image[index] * subjectWeight, subjectWeight), SIMD4(image[index] * backgroundWeight, backgroundWeight))
        }

        // Pull: half size down to 1 × 1.
        var levels: [Level] = []
        var fineWidth = width
        var fineHeight = height
        while fineWidth > 1 || fineHeight > 1 {
            let coarseWidth = (fineWidth + 1) / 2
            let coarseHeight = (fineHeight + 1) / 2
            var subject = [SIMD4<Float>](repeating: .zero, count: coarseWidth * coarseHeight)
            var background = subject
            for y in 0..<coarseHeight {
                for x in 0..<coarseWidth {
                    var subjectSum = SIMD4<Float>.zero
                    var backgroundSum = SIMD4<Float>.zero
                    for dy in 0..<2 {
                        for dx in 0..<2 {
                            let fineX = 2 * x + dx
                            let fineY = 2 * y + dy
                            guard fineX < fineWidth, fineY < fineHeight else { continue }
                            let fineIndex = fineY * fineWidth + fineX
                            if let previous = levels.last {
                                subjectSum += previous.subject[fineIndex]
                                backgroundSum += previous.background[fineIndex]
                            } else {
                                let pair = seeds(fineIndex)
                                subjectSum += pair.subject
                                backgroundSum += pair.background
                            }
                        }
                    }
                    subject[y * coarseWidth + x] = half(pullSum(subjectSum))
                    background[y * coarseWidth + x] = half(pullSum(backgroundSum))
                }
            }
            levels.append(Level(width: coarseWidth, height: coarseHeight, subject: subject, background: background))
            fineWidth = coarseWidth
            fineHeight = coarseHeight
        }

        // Push: from 1 × 1 up to half size.
        var filled: Level?
        for level in levels.reversed() {
            var subject = level.subject
            var background = level.background
            for index in subject.indices {
                if let coarse = filled {
                    let x = index % level.width
                    let y = index / level.width
                    subject[index] = half(fillWith(level.subject[index], sample(coarse.subject, coarse.width, coarse.height, x, y, level.width, level.height)))
                    background[index] = half(fillWith(level.background[index], sample(coarse.background, coarse.width, coarse.height, x, y, level.width, level.height)))
                } else {
                    subject[index] = half(normalized(level.subject[index]))
                    background[index] = half(normalized(level.background[index]))
                }
            }
            filled = Level(width: level.width, height: level.height, subject: subject, background: background)
        }

        return (0..<(width * height)).map { index in
            let pair = seeds(index)
            guard let coarse = filled else { return (SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(0, 0, 0, 0)) }
            let x = index % width
            let y = index / width
            return (
                fillWith(pair.subject, sample(coarse.subject, coarse.width, coarse.height, x, y, width, height)),
                fillWith(pair.background, sample(coarse.background, coarse.width, coarse.height, x, y, width, height))
            )
        }
    }

    private static func pullSum(_ sum: SIMD4<Float>) -> SIMD4<Float> {
        let weight = min(sum.w, 1)
        let color = SIMD3(sum.x, sum.y, sum.z) / max(sum.w, epsilon) * weight
        return SIMD4(color, weight)
    }

    private static func normalized(_ value: SIMD4<Float>) -> SIMD4<Float> {
        let color = SIMD3(value.x, value.y, value.z) / max(value.w, epsilon)
        return SIMD4(color, value.w > 0 ? 1 : 0)
    }

    private static func fillWith(_ seed: SIMD4<Float>, _ coarse: SIMD4<Float>) -> SIMD4<Float> {
        let room = 1 - seed.w
        return SIMD4(
            seed.x + room * coarse.x,
            seed.y + room * coarse.y,
            seed.z + room * coarse.z,
            seed.w + room * coarse.w
        )
    }

    /// Bilinear sample of a coarse level at the center of fine pixel (x, y), with clamped edges.
    private static func sample(
        _ values: [SIMD4<Float>],
        _ coarseWidth: Int,
        _ coarseHeight: Int,
        _ x: Int,
        _ y: Int,
        _ fineWidth: Int,
        _ fineHeight: Int
    ) -> SIMD4<Float> {
        let sampleX = min(max((Float(x) + 0.5) * Float(coarseWidth) / Float(fineWidth) - 0.5, 0), Float(coarseWidth - 1))
        let sampleY = min(max((Float(y) + 0.5) * Float(coarseHeight) / Float(fineHeight) - 0.5, 0), Float(coarseHeight - 1))
        let lowX = Int(sampleX.rounded(.down))
        let lowY = Int(sampleY.rounded(.down))
        let highX = min(lowX + 1, coarseWidth - 1)
        let highY = min(lowY + 1, coarseHeight - 1)
        let weightX = sampleX - Float(lowX)
        let weightY = sampleY - Float(lowY)
        func value(_ column: Int, _ row: Int) -> SIMD4<Float> { values[row * coarseWidth + column] }
        let top = value(lowX, lowY) + (value(highX, lowY) - value(lowX, lowY)) * weightX
        let bottom = value(lowX, highY) + (value(highX, highY) - value(lowX, highY)) * weightX
        return top + (bottom - top) * weightY
    }

    static func half(_ value: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(MaskFixtures.halfRounded(value.x), MaskFixtures.halfRounded(value.y), MaskFixtures.halfRounded(value.z), MaskFixtures.halfRounded(value.w))
    }

    static func smoothstep(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let t = min(max((value - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func dot(_ left: SIMD3<Float>, _ right: SIMD3<Float>) -> Float {
        (left * right).sum()
    }
}
