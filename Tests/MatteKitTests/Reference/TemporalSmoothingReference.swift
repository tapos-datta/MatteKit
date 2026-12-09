import Foundation

/// Plain CPU temporal smoothing: each frame keeps `smoothing` of the previous result where the masks are
/// close, fading to none between a difference of 0.1 and 0.3.
enum TemporalSmoothingReference {
    static func smooth(_ frames: [[Float]], smoothing: Float) -> [[Float]] {
        var results: [[Float]] = []
        for frame in frames {
            guard let previous = results.last else {
                results.append(frame)
                continue
            }
            results.append(zip(frame, previous).map { now, before in
                let keep = smoothing * (1 - smoothstep(0.1, 0.3, abs(now - before)))
                return now + (before - now) * keep
            })
        }
        return results
    }

    static func smoothstep(_ lower: Float, _ upper: Float, _ value: Float) -> Float {
        let t = min(max((value - lower) / (upper - lower), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
