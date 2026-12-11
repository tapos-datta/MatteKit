import Foundation
#if os(iOS) || os(tvOS) || os(visionOS)
import os
#endif

/// Peak memory of one refinement, estimated before any GPU work, so a photo that is too large fails with an
/// error instead of ending the app.
///
/// The values are bytes per image pixel at 24.5 MP: the process footprint of refine plus `cgImage()` on an
/// Apple M2 Pro, scaled to iOS by the ratio of one run measured on both (85 / 116.6). They include the output,
/// the pooled textures, and the buffers of Metal Performance Shaders and Core Image.
enum MemoryEstimate {
    static let consistentBytesPerPixel = 70
    static let blurFusionBytesPerPixel = 92
    static let reducedLargePassBytesPerPixel = 8
    static let edgeTintBytesPerPixel = 24
    static let foregroundBytesPerPixel = 8
    static let inwardFeatherBytesPerPixel = 8
    /// Eight `rgba32Float` statistics textures per pixel of the guide image.
    static let guidedFilterBytesPerGuidePixel = 128

    static func bytes(width: Int, height: Int, configuration: MatteConfiguration) -> Int {
        var perPixel: Int
        switch configuration.colorEstimation {
        case .consistent:
            perPixel = consistentBytesPerPixel
        case .blurFusion:
            perPixel = blurFusionBytesPerPixel
            if configuration.resolvedLargePassScale < 1.0 {
                perPixel += reducedLargePassBytesPerPixel
            }
        }
        if configuration.resolvedEdgeTint > 0.0 {
            perPixel += edgeTintBytesPerPixel
        }
        if configuration.outputsForeground {
            perPixel += foregroundBytesPerPixel
        }
        if configuration.resolvedInwardFeatherWidth(longSide: max(width, height)) > 0.0 {
            perPixel += inwardFeatherBytesPerPixel
        }
        var total = width * height * perPixel
        if case .guidedFilter(let radius, let epsilon) = configuration.maskRefinement {
            let plan = GuidedFilterPlan(radius: radius, epsilon: epsilon, width: width, height: height)
            total += plan.guideWidth * plan.guideHeight * guidedFilterBytesPerGuidePixel
        }
        return total
    }

    /// Memory that the app can still use before iOS ends it, or `nil` where the system has no such limit.
    /// macOS swaps instead of ending the app, so it reports nothing.
    static func availableBytes() -> Int? {
        #if os(iOS) || os(tvOS) || os(visionOS)
        let available = os_proc_available_memory()
        return available > 0 ? available : nil
        #else
        return nil
        #endif
    }
}
