import CoreImage

/// A source of masks: Apple Vision, a CoreML model, or any other segmentation method.
public protocol MaskProvider: Sendable {
    /// Returns a mask for `image`.
    ///
    /// The mask may have any size; MatteKit scales it to `image.extent`. MatteKit reads it as stored values
    /// (0 = background, 1 = foreground): its alpha when it has transparency, otherwise its red channel, so a
    /// mask from a PNG file, a cutout or a pixel buffer works as is.
    /// Throw `MatteError.noForegroundFound` when there is no subject.
    func mask(for image: CIImage) async throws -> CIImage

    /// Settings that suit this provider's masks. `MatteProcessor.cutout` uses them when no configuration is
    /// given. The default is `.photo`, which suits precise mattes.
    var recommendedConfiguration: MatteConfiguration { get }
}

extension MaskProvider {
    public var recommendedConfiguration: MatteConfiguration { .photo }
}
