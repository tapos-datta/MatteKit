import Foundation

/// Kernel size of the first, large Blur-Fusion pass.
public enum BlurSize: Sendable, Equatable {
    /// Scales with the short side of the image: about 131 px at 1080 px (12 %), never below 9 px.
    case automatic
    /// Fixed kernel size in full-resolution pixels. An even value is rounded up to the next odd value.
    case pixels(Int)
}

/// Alpha representation of the RGBA pixels that the caller reads.
public enum AlphaFormat: Sendable, Equatable {
    /// RGB holds the decontaminated foreground color, independent of alpha.
    case straight
    /// RGB is multiplied by alpha. Use it for direct compositing in Metal, Core Animation or AVFoundation.
    case premultiplied
}

/// Optional mask refinement that runs before foreground estimation.
public enum MaskRefinement: Sendable, Equatable {
    /// Color guided filter (He, Sun and Tang, "Guided Image Filtering"). It snaps a rough or low-resolution
    /// mask to the edges of the image.
    ///
    /// - Parameters:
    ///   - radius: Window radius in full-resolution pixels. `nil` uses 3 % of the short image side, at least 2 px.
    ///   - epsilon: Regularization on linear 0...1 colors. Smaller values follow image edges more tightly.
    case guidedFilter(radius: Int? = nil, epsilon: Float = 0.0001)
}

/// Which channel of the mask image holds the matte.
public enum MaskChannel: Sendable, Equatable {
    /// Alpha when any mask pixel is not opaque, such as a cutout PNG or an alpha-only image; otherwise red,
    /// as in a gray mask file or a Vision mask.
    case automatic
    /// The red channel, as a stored value. On a mask with transparency, red is read without the alpha.
    case red
    /// The alpha channel.
    case alpha
}

/// Width of an inward feather.
public enum FeatherWidth: Sendable, Equatable {
    /// 0.5 % of the long image side, from 2 to 24 px.
    case automatic
    /// Fixed width in pixels, from 0 to 32. 0 turns the feather off.
    case pixels(Float)
}

/// Optional change of the mask boundary. The default, `.none`, keeps soft masks such as hair untouched.
public struct EdgeAdjustment: Sendable, Equatable {
    /// Boundary shift in pixels, from −16 to 16. Negative values shrink the mask; positive values grow it.
    ///
    /// The shift uses a square window, so along diagonals the boundary moves up to √2 times further.
    public var shift: Float

    /// Gaussian softening of the boundary, as sigma in pixels, from 0 to 32.
    public var feather: Float

    /// Fade toward the inside of the boundary, for the color stages only. `nil` turns it off.
    ///
    /// The mask is smoothed with a 0.8 px Gaussian, which turns the stair-stepped edges of segmentation
    /// masks into a short antialiased ramp. A Gaussian with sigma = width / 2 then spreads the edge both
    /// ways, and the minimum with the smoothed mask keeps only its inner half, so the subject never grows.
    /// The color estimation and the edge tint treat the faded band as unsure; the output alpha keeps the mask
    /// as it is after `shift` and `feather`.
    public var inwardFeather: FeatherWidth?

    public init(shift: Float = 0.0, feather: Float = 0.0, inwardFeather: FeatherWidth? = nil) {
        self.shift = shift
        self.feather = feather
        self.inwardFeather = inwardFeather
    }

    /// No change.
    public static let none = EdgeAdjustment()
}

/// How the foreground color of edge pixels is estimated.
public enum ColorEstimation: Sendable, Equatable {
    /// Changes an edge color only where the photo shows background mixed into it.
    ///
    /// The nearest surely-opaque and surely-clear pixels give a local subject color S and background color B.
    /// The position of each edge pixel between B and S tells how much subject it holds, independent of the
    /// mask, so a mask that is too thin or unsure does not make the color estimate remove background that is
    /// not there. A pixel that is not a mix of S and B keeps its color: it is subject that S does not
    /// represent, such as a dark shirt next to bright skin.
    ///
    /// - Parameter protectsSubject: Where the mask is soft, a pixel never counts as more background than the
    ///   mask says. This keeps real subject colors where the photo is ambiguous, and removes a little less halo.
    case consistent(protectsSubject: Bool = true)

    /// Two-pass Blur-Fusion (Forte and Pitié, ICIP 2021) driven by the mask alpha, as in MatteKit 0.3.
    ///
    /// It uses `largeBlurSize`, `smallBlurSize`, `largePassScale` and `colorMaskExponent`. Where the mask
    /// alpha is below the true coverage it removes background that is not there, which can turn edges dark
    /// or fill them with nearby subject colors.
    case blurFusion
}

/// Settings for one refinement. Photo and video use the same pipeline and differ only in these values.
public struct MatteConfiguration: Sendable, Equatable {
    /// Foreground color estimation. The default is `.consistent()`.
    public var colorEstimation: ColorEstimation

    /// The mask channel to read. The default, `.automatic`, reads alpha when the mask has transparency.
    public var maskChannel: MaskChannel

    /// How strongly the edge band takes the hue of the nearby subject, from 0 (off) to 1. The default is 0.5.
    ///
    /// Runs after `colorEstimation`. The core is the surely-opaque part of the mask, eroded by a band of about
    /// 4 px at a short side of 1080 px. Pixels from the core boundary outward take the hue of the nearest core
    /// color and keep their brightness, limited to the brightness range of the core pixels nearby. This removes
    /// background hue that the color estimation keeps: blends that a too-wide mask calls opaque, and pixels
    /// whose mix it cannot measure. A real edge color that differs from the subject next to it, such as a
    /// white collar or a light strand in dark hair, takes some of that subject's hue. The alpha is not changed,
    /// so background that a too-wide mask shows as opaque stays visible.
    public var edgeTint: Float

    /// Kernel of the large pass, which estimates the smooth background color around each edge.
    /// Used by `.blurFusion` only.
    public var largeBlurSize: BlurSize

    /// Kernel of the small pass, which sharpens the foreground color estimate. Odd, at least 3.
    /// Used by `.blurFusion` only.
    public var smallBlurSize: Int

    /// Resolution scale of the large pass, from 0.25 to 1.0. Used by `.blurFusion` only.
    ///
    /// The large pass estimates low-frequency colors, so a value below 1.0 saves time with a small quality loss.
    public var largePassScale: Float

    /// Mask refinement before foreground estimation. `nil` uses the mask as given.
    public var maskRefinement: MaskRefinement?

    /// Boundary shift and feather, applied after `maskRefinement`.
    public var edge: EdgeAdjustment

    /// Exponent applied to the mask for color estimation only, from 1.0 to 4.0. The output alpha stays the mask.
    /// Used by `.blurFusion` only.
    ///
    /// Above 1.0, semi-transparent pixels take more of their color from the nearby subject and less from the
    /// observed pixel, which removes more background halo from masks whose soft band is too wide. 2.0 matches
    /// the classic "alpha squared" decontamination. Too high a value can darken highlights on fine strands.
    public var colorMaskExponent: Float

    /// When true, `MatteResult.foreground` holds the decontaminated colors. Costs one extra full-size texture.
    public var outputsForeground: Bool

    /// Alpha representation of `MatteResult.cgImage()` and of the pixel buffers of `VideoMatteSession`. PNG
    /// data is always straight, as the format requires.
    public var alphaFormat: AlphaFormat

    /// How much of the previous frame's mask a video frame keeps, from 0 (off) to 0.95.
    ///
    /// Segmentation masks flicker at the edge from frame to frame. Smoothing mixes each mask with the previous
    /// one where the two are close, and lets a large change through at once, so moving edges do not leave a
    /// ghost. Only `VideoMatteSession` uses it; `MatteProcessor` has no previous frame.
    public var temporalSmoothing: Float

    public init(
        colorEstimation: ColorEstimation = .consistent(),
        edgeTint: Float = 0.5,
        maskChannel: MaskChannel = .automatic,
        largeBlurSize: BlurSize = .automatic,
        smallBlurSize: Int = 7,
        largePassScale: Float = 1.0,
        maskRefinement: MaskRefinement? = nil,
        edge: EdgeAdjustment = .none,
        colorMaskExponent: Float = 1.0,
        outputsForeground: Bool = false,
        alphaFormat: AlphaFormat = .straight,
        temporalSmoothing: Float = 0.0
    ) {
        self.colorEstimation = colorEstimation
        self.edgeTint = edgeTint
        self.maskChannel = maskChannel
        self.largeBlurSize = largeBlurSize
        self.smallBlurSize = smallBlurSize
        self.largePassScale = largePassScale
        self.maskRefinement = maskRefinement
        self.edge = edge
        self.colorMaskExponent = colorMaskExponent
        self.outputsForeground = outputsForeground
        self.alphaFormat = alphaFormat
        self.temporalSmoothing = temporalSmoothing
    }

    /// Full quality for still images and stickers.
    public static let photo = MatteConfiguration()

    /// Live video: the large pass at half resolution, premultiplied alpha for compositing, and temporal
    /// smoothing against edge flicker.
    public static let video = MatteConfiguration(largePassScale: 0.5, alphaFormat: .premultiplied, temporalSmoothing: 0.6)
}

extension MatteConfiguration {
    /// Short image side at which the automatic large kernel is `automaticReferenceKernelSize`.
    static let automaticReferenceShortSide = 1080.0
    static let automaticReferenceKernelSize = 131.0
    static let automaticMinimumKernelSize = 9

    func resolvedLargeKernelSize(shortSide: Int) -> Int {
        switch largeBlurSize {
        case .automatic:
            let scaled = Self.automaticReferenceKernelSize * Double(shortSide) / Self.automaticReferenceShortSide
            return Self.oddKernelSize(Int(scaled.rounded()), minimum: Self.automaticMinimumKernelSize)
        case .pixels(let size):
            return Self.oddKernelSize(size, minimum: 3)
        }
    }

    var resolvedSmallKernelSize: Int {
        Self.oddKernelSize(smallBlurSize, minimum: 3)
    }

    var resolvedLargePassScale: Float {
        guard largePassScale.isFinite else { return 1.0 }
        return min(max(largePassScale, 0.25), 1.0)
    }

    /// Box filters in Metal Performance Shaders accept only odd kernel sizes.
    static func oddKernelSize(_ size: Int, minimum: Int) -> Int {
        let clamped = max(size, minimum)
        return clamped.isMultiple(of: 2) ? clamped + 1 : clamped
    }

    /// Guided-filter statistics need 32-bit floats. Above this short side they run at reduced resolution,
    /// which keeps four float textures small (He and Sun, "Fast Guided Filter", 2015).
    static let guidedFilterMaximumShortSide = 1080.0
    /// Tuned on synthetic scenes with low-resolution masks: 3 % with epsilon 0.0001 cut the edge error by
    /// 27–38 %. Larger windows scored better there but can smooth away fine hair in real photos.
    static let guidedFilterRelativeRadius = 0.03
    static let guidedFilterMinimumRadius = 2
    static let guidedFilterMinimumEpsilon: Float = 1e-6

    static let maximumEdgeShift: Float = 16.0
    static let maximumEdgeFeather: Float = 32.0

    var resolvedEdgeShift: Float {
        guard edge.shift.isFinite else { return 0.0 }
        return min(max(edge.shift, -Self.maximumEdgeShift), Self.maximumEdgeShift)
    }

    /// Below 1.0 the exponent would push colors toward the background and add halo.
    static let colorMaskExponentRange: ClosedRange<Float> = 1.0...4.0

    var resolvedColorMaskExponent: Float {
        guard colorMaskExponent.isFinite else { return 1.0 }
        return min(max(colorMaskExponent, Self.colorMaskExponentRange.lowerBound), Self.colorMaskExponentRange.upperBound)
    }

    static let edgeTintRange: ClosedRange<Float> = 0.0...1.0
    /// Band of the edge tint: 4 px at a short side of 1080 px, where the measurements were made. Blends widen
    /// with the image size.
    static let edgeTintReferenceBand = 4.0
    static let edgeTintBandRange: ClosedRange<Int> = 2...16

    var resolvedEdgeTint: Float {
        guard edgeTint.isFinite else { return 0.0 }
        return min(max(edgeTint, Self.edgeTintRange.lowerBound), Self.edgeTintRange.upperBound)
    }

    static func edgeTintBand(shortSide: Int) -> Int {
        let scaled = Int((edgeTintReferenceBand * Double(shortSide) / automaticReferenceShortSide).rounded())
        return min(max(scaled, edgeTintBandRange.lowerBound), edgeTintBandRange.upperBound)
    }

    /// Antialiasing sigma before the inward fade: enough to soften one-pixel steps.
    static let inwardFeatherAntialiasSigma: Float = 0.8
    static let inwardFeatherRelativeWidth = 0.005
    static let inwardFeatherAutomaticRange: ClosedRange<Float> = 2.0...24.0
    static let maximumInwardFeather: Float = 32.0

    /// Width in pixels for an image with `longSide`; 0 when the inward feather is off.
    func resolvedInwardFeatherWidth(longSide: Int) -> Float {
        switch edge.inwardFeather {
        case nil:
            return 0.0
        case .automatic:
            let width = Float((Double(longSide) * Self.inwardFeatherRelativeWidth).rounded())
            return min(max(width, Self.inwardFeatherAutomaticRange.lowerBound), Self.inwardFeatherAutomaticRange.upperBound)
        case .pixels(let width):
            guard width.isFinite else { return 0.0 }
            return min(max(width, 0.0), Self.maximumInwardFeather)
        }
    }

    /// Above 0.95 a still edge would take many seconds to follow a real change below the pass-through threshold.
    static let temporalSmoothingRange: ClosedRange<Float> = 0.0...0.95

    var resolvedTemporalSmoothing: Float {
        guard temporalSmoothing.isFinite else { return 0.0 }
        return min(max(temporalSmoothing, Self.temporalSmoothingRange.lowerBound), Self.temporalSmoothingRange.upperBound)
    }

    var resolvedEdgeFeather: Float {
        guard edge.feather.isFinite else { return 0.0 }
        return min(max(edge.feather, 0.0), Self.maximumEdgeFeather)
    }
}

/// Guided-filter sizes for one image.
struct GuidedFilterPlan: Equatable {
    let guideWidth: Int
    let guideHeight: Int
    let guideRadius: Int
    let epsilon: Float

    var kernelSize: Int { 2 * guideRadius + 1 }

    init(radius: Int?, epsilon: Float, width: Int, height: Int) {
        let shortSide = Double(min(width, height))
        let fullRadius = radius.map { max(1, $0) }
            ?? max(MatteConfiguration.guidedFilterMinimumRadius, Int((shortSide * MatteConfiguration.guidedFilterRelativeRadius).rounded()))
        let scale = min(1.0, MatteConfiguration.guidedFilterMaximumShortSide / shortSide)
        guideWidth = max(1, Int((Double(width) * scale).rounded()))
        guideHeight = max(1, Int((Double(height) * scale).rounded()))
        guideRadius = max(1, Int((Double(fullRadius) * scale).rounded()))
        self.epsilon = epsilon.isFinite ? max(epsilon, MatteConfiguration.guidedFilterMinimumEpsilon) : 0.0001
    }
}

