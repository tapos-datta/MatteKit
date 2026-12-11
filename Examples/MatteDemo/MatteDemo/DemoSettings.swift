import MatteKit

/// Values of the settings controls.
///
/// `configuration` is the only place where the controls become a `MatteConfiguration`, and
/// `init(configuration:)` the only place where a configuration becomes control values.
struct DemoSettings: Equatable {
    enum InwardFeatherMode: String, CaseIterable, Identifiable {
        case off
        case automatic
        case custom

        var id: Self { self }

        var title: String {
            switch self {
            case .off: "Off"
            case .automatic: "Auto"
            case .custom: "Custom"
            }
        }
    }

    /// The foreground color methods of `ColorEstimation`, as one picker.
    enum ColorMethod: String, CaseIterable, Identifiable {
        case consistent
        case consistentPhoto
        case blurFusion

        var id: Self { self }

        var title: String {
            switch self {
            case .consistent: "Consistent"
            case .consistentPhoto: "Photo only"
            case .blurFusion: "Blur-Fusion"
            }
        }

        var estimation: ColorEstimation {
            switch self {
            case .consistent: .consistent(protectsSubject: true)
            case .consistentPhoto: .consistent(protectsSubject: false)
            case .blurFusion: .blurFusion
            }
        }

        init(_ estimation: ColorEstimation) {
            switch estimation {
            case .consistent(let protectsSubject): self = protectsSubject ? .consistent : .consistentPhoto
            case .blurFusion: self = .blurFusion
            }
        }
    }

    enum LargePassScale: Float, CaseIterable, Identifiable {
        case full = 1.0
        case half = 0.5
        case quarter = 0.25

        var id: Self { self }

        var title: String {
            switch self {
            case .full: "1.0"
            case .half: "0.5"
            case .quarter: "0.25"
            }
        }

        /// The case closest to `value`, because a configuration can hold any scale from 0.25 to 1.0.
        static func nearest(to value: Float) -> LargePassScale {
            allCases.min { abs($0.rawValue - value) < abs($1.rawValue - value) } ?? .full
        }
    }

    static let colorExponentRange: ClosedRange<Float> = 1.0...4.0
    static let edgeTintRange: ClosedRange<Float> = 0.0...1.0
    static let inwardFeatherRange: ClosedRange<Float> = 1.0...32.0
    static let guidedRadiusRange: ClosedRange<Float> = 2.0...64.0
    static let edgeShiftRange: ClosedRange<Float> = -16.0...16.0
    static let featherRange: ClosedRange<Float> = 0.0...32.0
    static let temporalSmoothingRange: ClosedRange<Float> = 0.0...0.95
    static let defaultInwardFeatherPixels: Float = 8.0
    static let defaultGuidedRadius: Float = 16.0
    static let defaultGuidedEpsilon: Float = 0.0001

    var colorMethod: ColorMethod
    var edgeTint: Float
    /// Used by Blur-Fusion only.
    var colorExponent: Float
    var inwardFeatherMode: InwardFeatherMode
    var inwardFeatherPixels: Float
    var usesGuidedFilter: Bool
    var usesAutomaticGuidedRadius: Bool
    var guidedRadius: Float
    var edgeShift: Float
    var feather: Float
    /// Used by Blur-Fusion only.
    var largePassScale: LargePassScale
    /// Only the live camera uses it; a photo has no previous frame.
    var temporalSmoothing: Float

    /// Values without a control, such as the blur sizes and the guided-filter epsilon, come from here.
    private let base: MatteConfiguration

    init(configuration: MatteConfiguration = .photo) {
        base = configuration
        colorMethod = ColorMethod(configuration.colorEstimation)
        edgeTint = configuration.edgeTint
        colorExponent = configuration.colorMaskExponent

        switch configuration.edge.inwardFeather {
        case nil:
            inwardFeatherMode = .off
            inwardFeatherPixels = Self.defaultInwardFeatherPixels
        case .automatic:
            inwardFeatherMode = .automatic
            inwardFeatherPixels = Self.defaultInwardFeatherPixels
        case .pixels(let width) where width > 0.0:
            inwardFeatherMode = .custom
            inwardFeatherPixels = min(max(width, Self.inwardFeatherRange.lowerBound), Self.inwardFeatherRange.upperBound)
        case .pixels:
            // MatteKit treats a width of 0 as off.
            inwardFeatherMode = .off
            inwardFeatherPixels = Self.defaultInwardFeatherPixels
        }

        switch configuration.maskRefinement {
        case nil:
            usesGuidedFilter = false
            usesAutomaticGuidedRadius = true
            guidedRadius = Self.defaultGuidedRadius
        case .guidedFilter(let radius, _):
            usesGuidedFilter = true
            usesAutomaticGuidedRadius = radius == nil
            guidedRadius = radius.map(Float.init) ?? Self.defaultGuidedRadius
        }

        edgeShift = configuration.edge.shift
        feather = configuration.edge.feather
        largePassScale = .nearest(to: configuration.largePassScale)
        temporalSmoothing = configuration.temporalSmoothing
    }

    var configuration: MatteConfiguration {
        var configuration = base
        configuration.colorEstimation = colorMethod.estimation
        configuration.edgeTint = edgeTint
        configuration.colorMaskExponent = colorExponent
        configuration.edge.shift = edgeShift
        configuration.edge.feather = feather
        configuration.edge.inwardFeather = switch inwardFeatherMode {
        case .off: nil
        case .automatic: .automatic
        case .custom: .pixels(inwardFeatherPixels.rounded())
        }
        configuration.maskRefinement = usesGuidedFilter
            ? .guidedFilter(radius: usesAutomaticGuidedRadius ? nil : Int(guidedRadius.rounded()), epsilon: guidedEpsilon)
            : nil
        configuration.largePassScale = largePassScale.rawValue
        configuration.temporalSmoothing = temporalSmoothing
        return configuration
    }

    private var guidedEpsilon: Float {
        if case .guidedFilter(_, let epsilon) = base.maskRefinement {
            return epsilon
        }
        return Self.defaultGuidedEpsilon
    }
}
