import Foundation
import Testing

enum TestEnvironment {
    /// Vision cannot create an inference context on the iOS Simulator, so its tests run only on Macs and devices.
    static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    static let visionUnavailableReason: Comment = "Vision cannot create an inference context on the iOS Simulator"

    /// Paths of real photos for opt-in tests, separated by ":". The photos stay outside the repository.
    /// Example: `MATTEKIT_SAMPLE_PHOTOS=~/Pictures/a.jpg:~/Pictures/b.png swift test`
    static let samplePhotoPaths: [String] = {
        let value = ProcessInfo.processInfo.environment["MATTEKIT_SAMPLE_PHOTOS"] ?? ""
        return value.split(separator: ":").map { NSString(string: String($0)).expandingTildeInPath }
    }()
}
