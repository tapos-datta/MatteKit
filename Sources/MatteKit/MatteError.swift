import Foundation

/// Errors that MatteKit throws. A cancelled task throws `CancellationError` instead.
public enum MatteError: Error, Sendable, Equatable {
    /// The system has no Metal device.
    case metalUnavailable
    /// The Metal shader library could not be loaded or compiled.
    case shaderLibraryFailed(String)
    /// The GPU did not complete the work.
    case commandBufferFailed(String)
    /// The GPU refused the work because the app is in the background. iOS allows GPU work only in the
    /// foreground; try again when the app is active.
    case gpuNotPermitted
    /// The refinement needs more memory than the app has. `required` and `available` are in bytes;
    /// `available` is `nil` when the system did not report it, for example after a failed texture allocation.
    case insufficientMemory(required: Int, available: Int?)
    /// The image has an empty or infinite extent, or a side larger than the GPU texture limit.
    case invalidImage
    /// The mask has an empty extent.
    case invalidMask
    /// The result could not be converted to the requested output.
    case outputCreationFailed
    /// The mask provider found no subject in the image.
    case noForegroundFound
    /// The segmentation request failed.
    case segmentationFailed(String)
    /// A pixel buffer has a format that MatteKit cannot read.
    case unsupportedPixelFormat(OSType)
}

extension MatteError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            "This device has no Metal GPU, which MatteKit needs."
        case .shaderLibraryFailed(let detail):
            "The MatteKit GPU shaders could not be compiled: \(detail)"
        case .commandBufferFailed(let detail):
            "The GPU could not finish the refinement: \(detail)"
        case .gpuNotPermitted:
            "The GPU is not available while the app is in the background. Try again when the app is active."
        case .insufficientMemory(let required, let available):
            if let available {
                "The image needs about \(Self.megabytes(required)) of memory, but only \(Self.megabytes(available)) "
                    + "is free. Use a smaller image."
            } else {
                "There is not enough memory for the refinement (about \(Self.megabytes(required))). Use a smaller image."
            }
        case .invalidImage:
            "The image is empty, infinite, or larger than the GPU texture limit."
        case .invalidMask:
            "The mask is empty."
        case .outputCreationFailed:
            "The result could not be converted to the requested image format."
        case .noForegroundFound:
            "No subject was found in the image."
        case .segmentationFailed(let detail):
            "The subject could not be found: \(detail)"
        case .unsupportedPixelFormat(let format):
            "MatteKit cannot read pixel buffers of format \(Self.fourCharacterCode(format))."
        }
    }

    private static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    private static func fourCharacterCode(_ format: OSType) -> String {
        let characters = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((format >> $0) & 0xFF))) }
        let text = String(characters)
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " } ? "'\(text)'" : String(format)
    }
}
