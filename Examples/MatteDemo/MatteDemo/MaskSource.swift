import CoreImage
import MatteKit

/// Where the mask comes from.
enum MaskSource: String, CaseIterable, Identifiable, Sendable {
    case visionForeground
    case visionPerson
    case ownMask

    var id: Self { self }

    var title: String {
        switch self {
        case .visionForeground: "Vision subject"
        case .visionPerson: "Vision person"
        case .ownMask: "Own mask"
        }
    }

    var usesVision: Bool { self != .ownMask }

    /// Vision cannot create its inference context in the Simulator, so the app says so instead of failing.
    static var isVisionAvailable: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    var recommendedConfiguration: MatteConfiguration {
        switch self {
        case .visionForeground, .visionPerson:
            visionProvider?.recommendedConfiguration ?? .photo
        case .ownMask:
            // Own masks use the default of `MaskProvider`, which suits precise mattes.
            ImageMaskProvider(image: .empty()).recommendedConfiguration
        }
    }

    /// The provider for this source, or `nil` when the own mask is not picked yet.
    func provider(ownMask: CIImage?) -> (any MaskProvider)? {
        switch self {
        case .visionForeground, .visionPerson:
            visionProvider
        case .ownMask:
            ownMask.map(ImageMaskProvider.init(image:))
        }
    }

    private var visionProvider: VisionMaskProvider? {
        switch self {
        case .visionForeground: VisionMaskProvider(target: .foregroundSubjects)
        case .visionPerson: VisionMaskProvider(target: .person(quality: .accurate))
        case .ownMask: nil
        }
    }
}

/// Returns a mask that the user picked. MatteKit scales it to the photo.
struct ImageMaskProvider: MaskProvider {
    let image: CIImage

    func mask(for _: CIImage) async throws -> CIImage {
        image
    }
}
