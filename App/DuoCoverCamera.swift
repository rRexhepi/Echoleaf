#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import os

enum DuoCoverCaptureEvent: Equatable, Sendable {
    case started, interrupted, failed
}

@MainActor
protocol DuoCoverCapturing: Sendable {
    func start(_ id: UUID, report: @escaping @Sendable (DuoCoverCaptureEvent) -> Void)
    func stop(_ id: UUID)
}

protocol DuoCoverCaptureSession: AnyObject {
    var isRunning: Bool { get }
    var isInterrupted: Bool { get }
    func startRunning()
    func stopRunning()
}

extension AVCaptureSession: DuoCoverCaptureSession {}

/// All AVFoundation objects are confined to `queue`. The locked request lets
/// the scene invalidate work immediately, even during a blocking startRunning.
@available(iOS 27.1, *)
final class DuoCoverCamera: @unchecked Sendable {
    private let queue: DispatchQueue
    private let makeSession: @Sendable () throws -> (any DuoCoverCaptureSession)?
    private let cameraIsAllowed: @Sendable () -> Bool
    private let request = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private var activeCapture: ActiveCapture?

    init(
        queue: DispatchQueue = DispatchQueue(label: "com.rexhep.InkAndEcho.duo-cover-camera", qos: .userInitiated),
        makeSession: @escaping @Sendable () throws -> (any DuoCoverCaptureSession)? = { try DuoCoverCamera.makeSession() },
        cameraIsAllowed: @escaping @Sendable () -> Bool = {
            AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                && DuoCoverPolicy.PowerRestriction.current() == nil
        }
    ) {
        self.queue = queue
        self.makeSession = makeSession
        self.cameraIsAllowed = cameraIsAllowed
    }

    func start(_ id: UUID, report: @escaping @Sendable (DuoCoverCaptureEvent) -> Void) {
        request.withLock { $0 = id }
        queue.async { [self] in
            guard isRequested(id) else { return }
            stopOnQueue()
            guard cameraIsAllowed() else {
                finish(id, event: .interrupted, report: report)
                return
            }

            let session: any DuoCoverCaptureSession
            do {
                guard let configured = try makeSession() else {
                    finish(id, event: .failed, report: report)
                    return
                }
                session = configured
            } catch {
                finish(id, event: Self.event(for: error), report: report)
                return
            }

            guard isRequested(id) else { return }
            let capture = ActiveCapture(id: id, session: session)
            activeCapture = capture
            let center = NotificationCenter.default
            for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
                capture.observations.append(center.addObserver(forName: name, object: session, queue: nil) { @Sendable [weak self] notification in
                    let event: DuoCoverCaptureEvent = name == AVCaptureSession.wasInterruptedNotification
                        ? .interrupted : Self.event(for: notification.userInfo?[AVCaptureSessionErrorKey] as? Error)
                    self?.finish(id, event: event, report: report)
                })
            }

            guard cameraIsAllowed() else {
                finish(id, event: .interrupted, report: report)
                return
            }
            guard isRequested(id) else { return }
            session.startRunning()
            if session.isInterrupted || !cameraIsAllowed() {
                finish(id, event: .interrupted, report: report)
            } else if !session.isRunning {
                // A runtime notification may already have settled the attempt.
                finish(id, event: .failed, report: report)
            } else if isRequested(id) {
                report(.started)
            }
        }
    }

    func stop(_ id: UUID) {
        _ = invalidate(id)
        queue.async { [self] in
            if activeCapture?.id == id { stopOnQueue() }
        }
    }

    private func isRequested(_ id: UUID) -> Bool {
        request.withLock { $0 == id }
    }

    private func invalidate(_ id: UUID) -> Bool {
        request.withLock { request in
            guard request == id else { return false }
            request = nil
            return true
        }
    }

    private func finish(_ id: UUID, event: DuoCoverCaptureEvent, report: @escaping @Sendable (DuoCoverCaptureEvent) -> Void) {
        guard invalidate(id) else { return }
        queue.async { [self] in
            if activeCapture?.id == id { stopOnQueue() }
            report(event)
        }
    }

    static func event(for error: Error?) -> DuoCoverCaptureEvent {
        switch (error as? AVError)?.code {
        case .deviceInUseByAnotherApplication, .sessionWasInterrupted, .mediaServicesWereReset:
            return .interrupted
        default:
            return .failed
        }
    }

    private static func makeSession() throws -> AVCaptureSession? {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return nil
        }
        let formats = camera.formats.compactMap { format -> (format: AVCaptureDevice.Format, pixels: Int, duration: CMTime)? in
            guard !format.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureVideoDataOutput.self }),
                  let duration = format.videoSupportedFrameRateRanges.map(\.maxFrameDuration).max(),
                  duration.isNumeric, duration > .zero else { return nil }
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return (format, Int(size.width) * Int(size.height), duration)
        }
        guard let lowest = formats.min(by: { lhs, rhs in
            if lhs.pixels != rhs.pixels { return lhs.pixels < rhs.pixels }
            return lhs.duration > rhs.duration
        }) else { return nil }

        let input = try AVCaptureDeviceInput(device: camera)
        let session = AVCaptureSession()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { return nil }
        session.addInput(input)
        // This connection lets the capture session run. With no sample buffer
        // delegate, no camera frames are delivered to the app.
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return nil }
        session.addOutput(output)

        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.activeFormat = lowest.format
        if camera.isAutoVideoFrameRateEnabled { camera.isAutoVideoFrameRateEnabled = false }
        camera.activeVideoMinFrameDuration = lowest.duration
        camera.activeVideoMaxFrameDuration = lowest.duration
        return session
    }

    private func stopOnQueue() {
        activeCapture?.stop()
        activeCapture = nil
    }

    deinit {
        if let activeCapture {
            queue.async { activeCapture.stop() }
        }
    }

    // Owned by the camera queue, including cleanup after the controller dies.
    private final class ActiveCapture: @unchecked Sendable {
        let id: UUID
        let session: any DuoCoverCaptureSession
        var observations: [NSObjectProtocol] = []

        init(id: UUID, session: any DuoCoverCaptureSession) {
            self.id = id
            self.session = session
        }

        func stop() {
            observations.forEach(NotificationCenter.default.removeObserver)
            observations.removeAll()
            // Stop even if interrupted. AVFoundation can otherwise resume a
            // running request on its own when the interruption ends.
            session.stopRunning()
        }
    }
}

@available(iOS 27.1, *)
extension DuoCoverCamera: DuoCoverCapturing {}
#endif
