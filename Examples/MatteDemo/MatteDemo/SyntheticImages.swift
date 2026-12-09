import CoreImage

/// Generated scenes for previews and tests. The app bundles no photos, because sample photos need a license.
enum SyntheticImages {
    /// A warm subject disc on a bright blue-green background. The soft rim of the disc mixes in background
    /// color, the spill that MatteKit removes. The mask is the exact blend weight.
    static func scene(width: Int = 1200, height: Int = 1600) -> (image: CIImage, mask: CIImage) {
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let center = CIVector(x: extent.midX, y: extent.midY)
        let radius = Double(min(width, height)) * 0.32

        let background = CIImage(color: CIColor(red: 0.35, green: 0.75, blue: 0.95))
            .applyingFilter("CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0, y: CGFloat(height)),
                "inputColor0": CIColor(red: 0.15, green: 0.65, blue: 0.35),
                "inputColor1": CIColor(red: 0.45, green: 0.80, blue: 1.0),
            ])
            .cropped(to: extent)
        let subject = CIImage(color: CIColor(red: 0.55, green: 0.30, blue: 0.15)).cropped(to: extent)
        let mask = CIImage.empty()
            .applyingFilter("CIRadialGradient", parameters: [
                "inputCenter": center,
                "inputRadius0": radius,
                "inputRadius1": radius * 1.12,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black,
            ])
            .cropped(to: extent)
        let image = subject.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask,
        ])
        return (image, mask)
    }

    /// Renders `image` for previews.
    static func render(_ image: CIImage) -> CGImage? {
        CIContext().createCGImage(image, from: image.extent)
    }
}
