#if canImport(UIKit)
import CoreImage
import ImageIO
import UIKit

extension MatteProcessor {
    /// Cleans the edge colors of `image` with `mask`. Both images are turned upright by their orientation first.
    public func refine(
        image: UIImage,
        mask: UIImage,
        configuration: MatteConfiguration = .photo
    ) async throws -> MatteResult {
        guard let ciImage = Self.uprightCIImage(from: image) else { throw MatteError.invalidImage }
        guard let ciMask = Self.uprightCIImage(from: mask) else { throw MatteError.invalidMask }
        return try await refine(image: ciImage, mask: ciMask, configuration: configuration)
    }

    private static func uprightCIImage(from image: UIImage) -> CIImage? {
        let base: CIImage
        if let cgImage = image.cgImage {
            base = CIImage(cgImage: cgImage)
        } else if let ciImage = image.ciImage {
            base = ciImage
        } else {
            return nil
        }
        return base.oriented(CGImagePropertyOrientation(image.imageOrientation))
    }
}

extension MatteResult {
    /// The cutout as a `UIImage`, with `alphaFormat` alpha.
    public func uiImage(scale: CGFloat = 1.0) throws -> UIImage {
        UIImage(cgImage: try cgImage(), scale: scale, orientation: .up)
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
#endif
