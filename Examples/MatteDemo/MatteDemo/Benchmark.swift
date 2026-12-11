import CoreImage
import Foundation
import MatteKit

/// Median and 95th percentile of run times in milliseconds.
struct BenchmarkStatistics: Equatable {
    let median: Double
    let percentile95: Double

    /// The percentile uses the nearest-rank method, so it is always one of the measured values.
    init?(samples: [Double]) {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2.0 : sorted[middle]
        let rank = Int((0.95 * Double(sorted.count)).rounded(.up))
        percentile95 = sorted[max(rank, 1) - 1]
    }
}

/// Size limit for the benchmark image, to find the size at which memory becomes a problem.
enum BenchmarkMaximumSide: Int, CaseIterable, Identifiable {
    case full = 0
    case side4096 = 4096
    case side3072 = 3072
    case side2048 = 2048

    var id: Self { self }

    var title: String {
        self == .full ? "Full" : "\(rawValue)"
    }

    /// No color management: the photo and the mask keep their stored values, as MatteKit expects of a mask.
    private static let renderContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// The whole-pixel size of `image` with its long side limited, or `nil` when it needs no scaling.
    func scaledSize(of image: CIImage) -> CGSize? {
        let longSide = max(image.extent.width, image.extent.height)
        guard self != .full, longSide > CGFloat(rawValue) else { return nil }
        let scale = CGFloat(rawValue) / longSide
        return CGSize(
            width: (image.extent.width * scale).rounded(.down),
            height: (image.extent.height * scale).rounded(.down)
        )
    }

    /// The photo and its mask at this size, rendered once.
    ///
    /// A scaled `CIImage` is only a recipe: without the render, every timed run would scale the full photo and
    /// the full mask again, and the times would not be those of a photo of this size.
    func prepared(image: CIImage, mask: CIImage) throws -> (image: CIImage, mask: CIImage) {
        guard let size = scaledSize(of: image) else { return (image, mask) }
        let photoColorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // Masks are data; sRGB is the tag that MatteKit reads as stored values.
        let maskColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        return (
            try Self.render(Self.lanczos(image, to: size), colorSpace: photoColorSpace),
            try Self.render(Self.lanczos(mask, to: size), colorSpace: maskColorSpace)
        )
    }

    /// Scales `image` to exactly `size`, also when its aspect ratio differs, such as a mask from Vision.
    private static func lanczos(_ image: CIImage, to size: CGSize) -> CIImage {
        let scale = size.height / image.extent.height
        let aspectRatio = (size.width / image.extent.width) / scale
        let scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale,
            kCIInputAspectRatioKey: aspectRatio,
        ])
        // Lanczos output can start at a fractional origin and spill one pixel; MatteKit needs whole pixels.
        let extent = scaled.extent
        return scaled
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func render(_ image: CIImage, colorSpace: CGColorSpace) throws -> CIImage {
        guard let cgImage = renderContext.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw DemoError(message: "The benchmark could not scale the photo.")
        }
        return CIImage(cgImage: cgImage)
    }
}

struct BenchmarkCase: Identifiable, Sendable {
    let id: Int
    let title: String
    let configuration: MatteConfiguration
}

struct BenchmarkRow: Identifiable, Equatable {
    let id: Int
    let title: String
    let statistics: BenchmarkStatistics
    let peakMemory: UInt64
}

/// What one benchmark needs: the shared processor, the photo, and the mask that the photo already has.
struct BenchmarkInput: Sendable {
    let processor: MatteProcessor
    let image: CIImage
    let mask: CIImage
    let configuration: MatteConfiguration
}

enum Benchmark {
    static let warmUpRuns = 3
    static let measuredRuns = 20
    static let colorExponents: [Float] = [1.0, 2.0]
    static let largePassScales: [DemoSettings.LargePassScale] = [.full, .half, .quarter]

    /// Memory that one run can add, in bytes per image pixel, at 24.5 MP. The first run of a benchmark fills the
    /// texture pool. A later run adds its output texture, and the first run of a case also adds the textures
    /// that the pool does not hold yet: the switch from consistent colors to Blur-Fusion adds the most.
    ///
    /// Blur-Fusion without the edge tint took 85 bytes on an iPhone. The other values are scaled from it by
    /// the process footprint on a Mac with the same image: the first case, consistent colors with the edge
    /// tint, takes 1.02 times that run, and the switch to Blur-Fusion adds 0.41 times it. Both are rounded up.
    static let firstRunBytesPerPixel: UInt64 = 90
    static let laterRunBytesPerPixel: UInt64 = 35

    /// The consistent methods, which have no exponent or scale.
    static let consistentMethods: [DemoSettings.ColorMethod] = [.consistent, .consistentPhoto]

    /// Both consistent methods, then Blur-Fusion with every exponent and every large-pass scale. The other
    /// values come from the current settings.
    static func cases(from base: MatteConfiguration) -> [BenchmarkCase] {
        var cases: [BenchmarkCase] = []
        for method in consistentMethods {
            var configuration = base
            configuration.colorEstimation = method.estimation
            cases.append(BenchmarkCase(id: cases.count, title: method.title, configuration: configuration))
        }
        for exponent in colorExponents {
            for scale in largePassScales {
                var configuration = base
                configuration.colorEstimation = .blurFusion
                configuration.colorMaskExponent = exponent
                configuration.largePassScale = scale.rawValue
                cases.append(BenchmarkCase(
                    id: cases.count,
                    title: "Blur-Fusion exp \(exponent.formatted()) · scale \(scale.title)",
                    configuration: configuration
                ))
            }
        }
        return cases
    }

    /// Times refine plus export to `CGImage`, the work that a cutout needs before it can be shown.
    static func run(
        _ benchmarkCase: BenchmarkCase,
        image: CIImage,
        mask: CIImage,
        processor: MatteProcessor,
        isFirstCase: Bool = false
    ) async throws -> BenchmarkRow {
        let clock = ContinuousClock()
        let sampler = MemorySampler()
        sampler.start()
        defer { sampler.stop() }

        var samples: [Double] = []
        for runIndex in 0..<(warmUpRuns + measuredRuns) {
            try Task.checkCancellation()
            let bytesPerPixel = isFirstCase && runIndex == 0 ? firstRunBytesPerPixel : laterRunBytesPerPixel
            try checkMemory(for: image.extent.size, bytesPerPixel: bytesPerPixel)
            let duration = try await clock.measure {
                let result = try await processor.refine(image: image, mask: mask, configuration: benchmarkCase.configuration)
                _ = try result.cgImage()
            }
            if runIndex >= warmUpRuns {
                samples.append(duration.milliseconds)
            }
        }

        guard let statistics = BenchmarkStatistics(samples: samples) else {
            throw CancellationError()
        }
        return BenchmarkRow(id: benchmarkCase.id, title: benchmarkCase.title, statistics: statistics, peakMemory: sampler.stop())
    }

    /// Stops the benchmark with a message before a run that could exceed the memory limit of the app. iOS ends
    /// an app at its limit without a crash report, so the run must not start.
    static func checkMemory(for imageSize: CGSize, bytesPerPixel: UInt64) throws {
        guard let available = MemoryProbe.availableBytes() else { return }
        let required = UInt64(imageSize.width * imageSize.height) * bytesPerPixel
        guard required > available else { return }
        throw DemoError(message: "Not enough memory for \(Int(imageSize.width))×\(Int(imageSize.height)): a run needs about \(Int(required.megabytes)) MB and \(Int(available.megabytes)) MB is free. Choose a smaller maximum side.")
    }

    /// A plain-text table for the clipboard.
    static func report(rows: [BenchmarkRow], imageSize: CGSize, deviceName: String) -> String {
        var lines = [
            "MatteKit benchmark · \(deviceName) · \(Int(imageSize.width))×\(Int(imageSize.height))",
            "\(warmUpRuns) warm-up + \(measuredRuns) runs, refine + CGImage",
            "case                    median ms   p95 ms   peak MB",
        ]
        for row in rows {
            lines.append(
                row.title.padding(toLength: 24, withPad: " ", startingAt: 0)
                    + String(format: "%9.1f %8.1f %9.0f", row.statistics.median, row.statistics.percentile95, row.peakMemory.megabytes)
            )
        }
        return lines.joined(separator: "\n")
    }

    /// The hardware model, such as `iPhone16,1`, and the system version.
    static var deviceName: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let hardware = withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        // In the Simulator the hardware is the Mac ("arm64"); the simulated model is in the environment.
        let machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "\($0) Simulator" } ?? hardware
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(machine) iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }
}

extension UInt64 {
    var megabytes: Double {
        Double(self) / 1_048_576.0
    }
}
