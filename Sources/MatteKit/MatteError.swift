import Foundation

/// Errors that MatteKit throws.
public enum MatteError: Error, Sendable, Equatable {
    /// The system has no Metal device.
    case metalUnavailable
    /// The Metal shader library could not be loaded or compiled.
    case shaderLibraryFailed(String)
    /// The GPU did not complete the work.
    case commandBufferFailed(String)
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
