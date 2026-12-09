import AVFoundation
import CoreImage
import MatteKit
import Observation
import os
import Vision

/// One processed camera frame and the rolling timings, ready for display.
struct LiveFrame: @unchecked Sendable {
    // CGImage is immutable, so sharing it between the camera queue and the main actor is safe.
    let raw: CGImage
    let refined: CGImage
    let size: CGSize
    let maskStatistics: BenchmarkStatistics?
    let refineStatistics: BenchmarkStatistics?
}

/// The live camera tab: camera choice, settings, and the newest frame.
@MainActor
@Observable
final class LiveCameraModel {
    /// Vision masks are too opaque at hair edges like in photos, so the Vision values apply, plus the video values.
    static var defaultConfiguration: MatteConfiguration {
        var configuration = VisionMaskProvider(target: .person(quality: .balanced)).recommendedConfiguration
        let video = MatteConfiguration.video
        configuration.largePassScale = video.largePassScale
        configuration.alphaFormat = video.alphaFormat
        configuration.temporalSmoothing = video.temporalSmoothing
        return configuration
    }

    var settings = DemoSettings(configuration: LiveCameraModel.defaultConfiguration) {
        didSet { processor.configuration = settings.configuration }
    }
    private(set) var frame: LiveFrame?
    private(set) var message: String?
    private(set) var position = AVCaptureDevice.Position.back

    private let camera = CameraCapture()
    private let processor = LiveFrameProcessor(configuration: LiveCameraModel.defaultConfiguration)

    init() {
        processor.onFrame = { [weak self] frame in
            Task { @MainActor in self?.show(frame) }
        }
        processor.onFailure = { [weak self] text in
            Task { @MainActor in self?.message = text }
        }
    }

    func start() async {
        message = nil
        do {
            try await camera.start(position: position, delegate: processor)
        } catch {
            message = DemoModel.describe(error)
        }
    }

    func stop() {
        camera.stop()
    }

    func switchCamera() async {
        position = position == .back ? .front : .back
        // Frames of the other camera have no relation to the previous mask.
        processor.requestReset()
        frame = nil
        await start()
    }

    func resetSettings() {
        settings = DemoSettings(configuration: Self.defaultConfiguration)
    }

    private func show(_ newFrame: LiveFrame) {
        frame = newFrame
        message = nil
    }
}

/// Makes the Vision mask and refines each frame on the camera queue.
///
/// The camera calls `captureOutput` on one serial queue, so `session`, `visionHandler`, `context` and the time
/// samples are used from that queue only. Values that the main actor sets go through locks.
final class LiveFrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Frames that the median and p95 cover: two seconds at 30 frames per second.
    static let sampleCount = 60

    var onFrame: (@Sendable (LiveFrame) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    var configuration: MatteConfiguration {
        get { configurationLock.withLock { $0 } }
        set { configurationLock.withLock { $0 = newValue } }
    }

    private let configurationLock: OSAllocatedUnfairLock<MatteConfiguration>
    private let resetLock = OSAllocatedUnfairLock(initialState: false)
    private var session: VideoMatteSession?
    private let visionHandler = VNSequenceRequestHandler()
    private let personRequest: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()
    private let context = CIContext()
    private var maskTimes: [Double] = []
    private var refineTimes: [Double] = []

    init(configuration: MatteConfiguration) {
        configurationLock = OSAllocatedUnfairLock(initialState: configuration)
    }

    /// The next frame starts without the previous mask.
    func requestReset() {
        resetLock.withLock { $0 = true }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        do {
            let session = try currentSession()
            session.configuration = configuration
            if resetLock.withLock({ state in defer { state = false }; return state }) {
                session.reset()
                maskTimes.removeAll()
                refineTimes.removeAll()
            }

            let clock = ContinuousClock()
            let maskStart = clock.now
            try visionHandler.perform([personRequest], on: image)
            guard let mask = personRequest.results?.first?.pixelBuffer else {
                throw MatteError.segmentationFailed("Vision returned no mask.")
            }
            let maskTime = clock.now - maskStart

            let refineStart = clock.now
            let cutout = try session.process(image: image, mask: mask)
            let refineTime = clock.now - refineStart

            Self.append(maskTime.milliseconds, to: &maskTimes)
            Self.append(refineTime.milliseconds, to: &refineTimes)

            let rawImage = CIImage(cvPixelBuffer: image)
            guard
                let raw = context.createCGImage(rawImage, from: rawImage.extent),
                let refined = context.createCGImage(CIImage(cvPixelBuffer: cutout), from: rawImage.extent)
            else { return }
            onFrame?(LiveFrame(
                raw: raw,
                refined: refined,
                size: rawImage.extent.size,
                maskStatistics: BenchmarkStatistics(samples: maskTimes),
                refineStatistics: BenchmarkStatistics(samples: refineTimes)
            ))
        } catch {
            onFailure?(DemoModel.describe(error))
        }
    }

    private func currentSession() throws -> VideoMatteSession {
        if let session {
            return session
        }
        let newSession = try VideoMatteSession(configuration: configuration)
        session = newSession
        return newSession
    }

    private static func append(_ value: Double, to samples: inout [Double]) {
        samples.append(value)
        if samples.count > sampleCount {
            samples.removeFirst(samples.count - sampleCount)
        }
    }
}
