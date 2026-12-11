import CoreImage
import Foundation
import Vision

/// Masks from Apple Vision.
public struct VisionMaskProvider: MaskProvider {
    public enum Target: Sendable, Equatable {
        /// All salient foreground objects, people and animals included (`VNGenerateForegroundInstanceMaskRequest`).
        case foregroundSubjects
        /// People only (`VNGeneratePersonSegmentationRequest`).
        case person(quality: PersonQuality)
    }

    public enum PersonQuality: Sendable, Equatable {
        case fast
        case balanced
        case accurate
    }

    /// A person mask has a person only when at least one pixel reaches this value. Vision returns a mask,
    /// not an error, when there is no person, and the accurate level leaves weak values up to about 0.08 in it.
    static let emptyPersonMaskThreshold: Float = 0.5

    public let target: Target

    public init(target: Target = .foregroundSubjects) {
        self.target = target
    }

    /// Vision masks are too opaque at hair edges, so Blur-Fusion colors come from mask² (100 portraits: less
    /// halo than exponent 1 on 99).
    ///
    /// MatteKit makes the whole edge here, so the edge tint runs at full strength. On 100 portraits with true
    /// alpha (PPM-100) it lowers the visible halo clearly, and real subject edge colors change little more. No
    /// inward feather: the cutout keeps the Vision mask as alpha, and as a mask for colors only the feather
    /// changed more than twice as many subject edge pixels for a small halo gain.
    public var recommendedConfiguration: MatteConfiguration {
        var configuration = MatteConfiguration.photo
        configuration.colorMaskExponent = 2.0
        configuration.edgeTint = 1.0
        return configuration
    }

    /// - Throws: `CancellationError` when the task is cancelled before or during the request. Vision cannot be
    ///   stopped once it runs, so a request that started finishes before the error.
    public func mask(for image: CIImage) async throws -> CIImage {
        try Task.checkCancellation()
        let target = target
        // Vision blocks the calling thread, so it runs on a dispatch queue instead of the cooperative pool.
        let mask: CIImage = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try Self.makeMask(for: image, target: target))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        return mask
    }

    private static func makeMask(for image: CIImage, target: Target) throws -> CIImage {
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            switch target {
            case .foregroundSubjects:
                let request = VNGenerateForegroundInstanceMaskRequest()
                try handler.perform([request])
                guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
                    throw MatteError.noForegroundFound
                }
                let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
                return try MaskPixelBuffer.makeImage(buffer)

            case .person(let quality):
                let request = VNGeneratePersonSegmentationRequest()
                request.qualityLevel = switch quality {
                case .fast: .fast
                case .balanced: .balanced
                case .accurate: .accurate
                }
                request.outputPixelFormat = kCVPixelFormatType_OneComponent8
                try handler.perform([request])
                guard let buffer = request.results?.first?.pixelBuffer,
                      try MaskPixelBuffer.maximumValue(buffer) >= emptyPersonMaskThreshold
                else {
                    throw MatteError.noForegroundFound
                }
                return try MaskPixelBuffer.makeImage(buffer)
            }
        } catch let error as MatteError {
            throw error
        } catch {
            throw MatteError.segmentationFailed(error.localizedDescription)
        }
    }
}
