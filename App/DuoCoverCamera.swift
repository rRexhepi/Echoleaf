#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import os

/// All AVFoundation objects are confined to `queue`. The locked request lets
/// the scene invalidate work immediately, even during a blocking startRunning.
@available(iOS 27.1, *)
final class DuoCoverCamera: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.rexhep.InkAndEcho.duo-cover-camera", qos: .userInitiated)
    private let request = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private var activeCapture: ActiveCapture?

    func start(_ id: UUID, didStart: @escaping @Sendable (Bool) -> Void, didFail: @escaping @Sendable () -> Void) {
        request.withLock { $0 = id }
        queue.async { [self] in
            guard self.isRequested(id) else { return }
            self.stopOnQueue()

            guard let session = try? self.makeSession(), self.isRequested(id) else {
                didStart(false)
                return
            }
            let capture = ActiveCapture(id: id, session: session)
            self.activeCapture = capture
            let center = NotificationCenter.default
            for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
                capture.observations.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                    guard let self else { return }
                    let wasRequested = self.request.withLock { request in
                        guard request == id else { return false }
                        request = nil
                        return true
                    }
                    guard wasRequested else { return }
                    self.queue.async {
                        if self.activeCapture?.id == id { self.stopOnQueue() }
                        didFail()
                    }
                })
            }

            guard self.isRequested(id) else {
                self.stopOnQueue()
                didStart(false)
                return
            }
            session.startRunning()
            guard self.isRequested(id), session.isRunning, !session.isInterrupted else {
                self.stopOnQueue()
                didStart(false)
                return
            }
            didStart(true)
        }
    }

    func stop() {
        request.withLock { $0 = nil }
        queue.async { self.stopOnQueue() }
    }

    private func isRequested(_ id: UUID) -> Bool {
        request.withLock { $0 == id }
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            && DuoCoverPolicy.PowerRestriction.current() == nil
    }

    private func makeSession() throws -> AVCaptureSession? {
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
        let session: AVCaptureSession
        var observations: [NSObjectProtocol] = []

        init(id: UUID, session: AVCaptureSession) {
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
#endif
