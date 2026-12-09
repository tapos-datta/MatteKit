import AVFoundation

/// Runs a capture session that delivers portrait 32BGRA frames to a delegate on `frameQueue`.
///
/// AVFoundation recommends a serial queue for session changes, because `startRunning` blocks. Every use of
/// `session` and `output` happens on `sessionQueue`, which makes the unchecked `Sendable` safe.
final class CameraCapture: @unchecked Sendable {
    enum Failure: LocalizedError {
        case accessDenied
        case cameraUnavailable

        var errorDescription: String? {
            switch self {
            case .accessDenied: "MatteDemo may not use the camera. Allow it in Settings › Privacy › Camera."
            case .cameraUnavailable: "No camera is available. The live view needs an iPhone or iPad."
            }
        }
    }

    let frameQueue = DispatchQueue(label: "CameraCapture.frames", qos: .userInitiated)
    private let sessionQueue = DispatchQueue(label: "CameraCapture.session")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()

    /// Asks for camera access the first time; later calls return the stored answer.
    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    /// Selects the camera at `position` and starts the session.
    func start(position: AVCaptureDevice.Position, delegate: any AVCaptureVideoDataOutputSampleBufferDelegate & Sendable) async throws {
        guard await Self.requestAccess() else { throw Failure.accessDenied }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            sessionQueue.async { [self] in
                do {
                    try configure(position: position, delegate: delegate)
                    if !session.isRunning {
                        session.startRunning()
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func configure(position: AVCaptureDevice.Position, delegate: any AVCaptureVideoDataOutputSampleBufferDelegate & Sendable) throws {
        guard
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
            let input = try? AVCaptureDeviceInput(device: device)
        else {
            throw Failure.cameraUnavailable
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // 1080p is the size that the video speed target is measured at.
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        }
        for oldInput in session.inputs {
            session.removeInput(oldInput)
        }
        guard session.canAddInput(input) else { throw Failure.cameraUnavailable }
        session.addInput(input)

        if !session.outputs.contains(output) {
            // MatteKit reads 32BGRA; the camera's native YUV would need a conversion first.
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            // A frame that arrives while the last one is still processed is dropped, so latency stays low.
            output.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(output) else { throw Failure.cameraUnavailable }
            session.addOutput(output)
        }
        output.setSampleBufferDelegate(delegate, queue: frameQueue)

        if let connection = output.connection(with: .video) {
            // Portrait buffers, so Vision and the display need no rotation.
            if connection.isVideoRotationAngleSupported(90.0) {
                connection.videoRotationAngle = 90.0
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = position == .front
            }
        }
    }
}
