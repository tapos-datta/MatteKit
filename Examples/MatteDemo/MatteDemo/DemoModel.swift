import CoreImage
import Foundation
import MatteKit
import Observation
import Photos

/// Timings and memory of one processed photo.
struct DemoMetrics: Equatable, Sendable {
    let imageSize: CGSize
    /// `nil` when the mask of the previous run was used again.
    let maskTime: Duration?
    /// Refine plus export to `CGImage`.
    let refineTime: Duration
    let peakMemory: UInt64
}

/// What the result screen shows.
struct DemoResult {
    let matte: MatteResult
    /// The MatteKit cutout.
    let refined: CGImage
    /// Original pixels with the final mask as alpha, to compare with `refined`.
    let plain: CGImage
    /// The final mask as a gray image.
    let mask: CGImage
    let metrics: DemoMetrics
}

enum DemoStatus: Equatable {
    case idle
    case processing
    case message(String)
}

struct DemoError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

@MainActor
@Observable
final class DemoModel {
    /// Slider changes arrive many times a second; this waits for the user to pause.
    static let settingsDelay = Duration.milliseconds(250)
    static let noticeDuration = Duration.seconds(2.5)

    var photo: CIImage? {
        didSet {
            photoPreview = photo.flatMap { context.createCGImage($0, from: $0.extent) }
            inputDidChange()
        }
    }

    var ownMask: CIImage? {
        didSet {
            if source == .ownMask {
                inputDidChange()
            }
        }
    }

    var source: MaskSource = .visionForeground {
        didSet {
            guard source != oldValue else { return }
            settings = DemoSettings(configuration: source.recommendedConfiguration)
            inputDidChange()
        }
    }

    var settings = DemoSettings(configuration: MaskSource.visionForeground.recommendedConfiguration) {
        didSet {
            guard settings != oldValue else { return }
            scheduleProcessing(after: Self.settingsDelay)
        }
    }

    private(set) var result: DemoResult?
    private(set) var status = DemoStatus.idle
    /// The photo as it was picked, shown until the first result exists.
    private(set) var photoPreview: CGImage?
    /// A short message, such as "Saved to Photos", that clears itself.
    private(set) var notice: String?

    /// One processor for the life of the app: it caches pipelines and textures.
    private let processor: MatteProcessor?
    private let context = CIContext()
    /// Changes when the photo, the source or the own mask changes. The cached mask belongs to one generation.
    private var inputGeneration = 0
    private var cachedMask: (generation: Int, mask: CIImage)?
    private var processingTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    init() {
        processor = try? MatteProcessor()
    }

    func resetSettings() {
        settings = DemoSettings(configuration: source.recommendedConfiguration)
    }

    /// Processes the current input now and returns when the result is ready.
    func processNow() async {
        processingTask?.cancel()
        let task = Task { await process() }
        processingTask = task
        await task.value
    }

    func cancelProcessing() {
        processingTask?.cancel()
        processingTask = nil
        if status == .processing {
            status = .idle
        }
    }

    func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: Self.noticeDuration)
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    func saveToPhotos() async {
        guard let matte = result?.matte else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try matte.pngData() }.value
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard authorization == .authorized || authorization == .limited else {
                throw DemoError(message: "MatteDemo may not add photos. Allow it in Settings › Privacy › Photos.")
            }
            try await PHPhotoLibrary.shared().performChanges(Self.addPhotoChange(data: data))
            show(notice: "Saved to Photos")
        } catch {
            show(notice: Self.describe(error))
        }
    }

    /// Photos runs the change block on its own queue. A closure written inside this main-actor class would be
    /// main-actor isolated, and the Swift 6 runtime stops the app when Photos calls it, so it is made here.
    private nonisolated static func addPhotoChange(data: Data) -> @Sendable () -> Void {
        {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// The photo, its mask and the processor for a benchmark. Makes the mask when no run has made it yet.
    /// It also releases the current result. At full size the result holds the refined texture and three
    /// full-size images, memory that the benchmark needs.
    func benchmarkInput() async throws -> BenchmarkInput {
        cancelProcessing()
        result = nil
        guard let photo else { throw DemoError(message: "Pick a photo first.") }
        guard let processor else { throw DemoError(message: Self.metalUnavailableMessage) }
        let mask = try await currentMask(for: photo)
        return BenchmarkInput(processor: processor, image: photo, mask: mask, configuration: settings.configuration)
    }

    /// Makes the result again if a benchmark released it.
    func benchmarkDidEnd() {
        if result == nil {
            scheduleProcessing(after: .zero)
        }
    }

    private func inputDidChange() {
        inputGeneration += 1
        cachedMask = nil
        result = nil
        scheduleProcessing(after: .zero)
    }

    private func scheduleProcessing(after delay: Duration) {
        processingTask?.cancel()
        processingTask = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await process()
        }
    }

    private func process() async {
        guard let photo else {
            status = .idle
            return
        }
        guard let processor else {
            status = .message(Self.metalUnavailableMessage)
            return
        }
        if source.usesVision && !MaskSource.isVisionAvailable {
            status = .message("Vision does not run in the Simulator. Choose “Own mask”, or run the app on an iPhone.")
            return
        }
        if source == .ownMask && ownMask == nil {
            status = .message("Pick a mask image: white is the subject, black is the background.")
            return
        }

        status = .processing
        let configuration = settings.configuration
        let clock = ContinuousClock()
        let sampler = MemorySampler()
        sampler.start()
        defer { sampler.stop() }

        do {
            let reusesMask = cachedMask?.generation == inputGeneration
            let maskStart = clock.now
            let mask = try await currentMask(for: photo)
            let maskTime = reusesMask ? nil : clock.now - maskStart
            try Task.checkCancellation()

            let refineStart = clock.now
            let matte = try await processor.refine(image: photo, mask: mask, configuration: configuration)
            let refined = try await Task.detached(priority: .userInitiated) { try matte.cgImage() }.value
            let refineTime = clock.now - refineStart
            let peakMemory = sampler.stop()
            try Task.checkCancellation()

            let context = context
            let (plain, maskImage) = try await Task.detached(priority: .userInitiated) {
                try Self.renderComparison(photo: photo, matte: matte, context: context)
            }.value
            try Task.checkCancellation()

            result = DemoResult(
                matte: matte,
                refined: refined,
                plain: plain,
                mask: maskImage,
                metrics: DemoMetrics(
                    imageSize: photo.extent.size,
                    maskTime: maskTime,
                    refineTime: refineTime,
                    peakMemory: peakMemory
                )
            )
            status = .idle
        } catch is CancellationError {
            // A newer request replaced this one and sets its own status.
        } catch {
            status = .message(Self.describe(error))
        }
    }

    /// Vision runs again only when the photo or the source changes, not when a setting changes.
    private func currentMask(for photo: CIImage) async throws -> CIImage {
        let generation = inputGeneration
        if let cachedMask, cachedMask.generation == generation {
            return cachedMask.mask
        }
        guard let provider = source.provider(ownMask: ownMask) else {
            throw DemoError(message: "Pick a mask image first.")
        }
        let mask = try await provider.mask(for: photo)
        if generation == inputGeneration {
            cachedMask = (generation, mask)
        }
        return mask
    }

    /// The alpha of `matte.image` is the final mask, so the plain cutout differs from MatteKit only in color.
    private nonisolated static func renderComparison(
        photo: CIImage,
        matte: MatteResult,
        context: CIContext
    ) throws -> (plain: CGImage, mask: CGImage) {
        let extent = matte.image.extent
        let plainImage = photo.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: matte.image,
        ])
        guard
            let plain = context.createCGImage(plainImage, from: extent, format: .RGBA8, colorSpace: matte.colorSpace),
            let mask = context.createCGImage(matte.mask, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else {
            throw MatteError.outputCreationFailed
        }
        return (plain, mask)
    }

    private nonisolated static let metalUnavailableMessage = "Metal is not available on this device."

    /// Also used on the camera queue, so it reads no state.
    nonisolated static func describe(_ error: any Error) -> String {
        switch error {
        case let error as MatteError:
            switch error {
            case .noForegroundFound: "No subject found in this photo."
            case .segmentationFailed(let reason): "Vision failed: \(reason)"
            case .invalidImage: "The photo is empty or larger than the GPU texture limit."
            case .invalidMask: "The mask image is empty."
            case .metalUnavailable: metalUnavailableMessage
            case .unsupportedPixelFormat: "The mask has a pixel format that MatteKit cannot read."
            case .shaderLibraryFailed(let reason), .commandBufferFailed(let reason): "GPU error: \(reason)"
            case .outputCreationFailed: "The cutout could not be created."
            }
        default:
            error.localizedDescription
        }
    }
}

extension DemoModel {
    /// A model with a synthetic scene and its own mask, for previews.
    static func preview() -> DemoModel {
        let model = DemoModel()
        let scene = SyntheticImages.scene()
        model.source = .ownMask
        model.ownMask = scene.mask
        model.photo = scene.image
        return model
    }
}
