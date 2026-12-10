#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import InkAndEchoCore
import SwiftData
import SwiftUI

@available(iOS 27.1, *)
struct DuoCoverScene<Content: View>: View {
    @AppStorage("inkandecho.lastOpenedBookID") private var lastOpenedBookID = ""
    let content: Content

    var body: some View {
        DuoCoverSceneContent(bookID: UUID(uuidString: lastOpenedBookID), content: content)
    }
}

@available(iOS 27.1, *)
private struct DuoCoverSceneContent<Content: View>: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var books: [Book]
    @State private var cover = DuoCoverController()
    let content: Content

    init(bookID: UUID?, content: Content) {
        if let bookID {
            _books = Query(filter: #Predicate<Book> { $0.id == bookID })
        } else {
            _books = Query(filter: #Predicate<Book> { _ in false })
        }
        self.content = content
    }

    var body: some View {
        content
            .environment(cover)
            .environment(\.hasDuoHinge, cover.hasObservedHinge)
            .background { WindowProbe(cover: cover).allowsHitTesting(false) }
            .onChange(of: books.first, initial: true) { _, book in cover.setBook(book) }
            .onChange(of: scenePhase, initial: true) { _, phase in cover.scenePhaseChanged(phase) }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)
                .receive(on: DispatchQueue.main)) { notification in
                    cover.sceneActivationChanged(notification, phase: .active)
                }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)
                .receive(on: DispatchQueue.main)) { notification in
                    cover.sceneActivationChanged(notification, phase: .inactive)
                }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)
                .receive(on: DispatchQueue.main)) { notification in
                    cover.sceneActivationChanged(notification, phase: .background)
                }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: DispatchQueue.main)) { _ in cover.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in cover.refresh() }
            .onDisappear { cover.detach() }
            .sceneAccessory {
                ForEach(cover.accessoryRegistrations, id: \.self) { registration in
                    CameraCaptureAccessory(isEnabled: Binding(
                        get: { cover.accessoryRegistrations.contains(registration) },
                        set: { @Sendable enabled in
                            Task { @MainActor in cover.accessoryEnabledChanged(enabled, registration: registration) }
                        }
                    )) {
                        if let book = cover.book {
                            DuoBookCover(book: book)
                        }
                    }
                    .onAvailabilityChange { @Sendable available in
                        Task { @MainActor in cover.accessoryAvailabilityChanged(available, registration: registration) }
                    }
                }
            }
    }
}

@available(iOS 27.1, *)
@MainActor
protocol DuoCoverWindowProbe: AnyObject {
    var windowScene: UIWindowScene? { get }
    var activationState: UIScene.ActivationState? { get }
    var attachmentID: UUID? { get }
    var fillsInnerDisplay: Bool { get }
}

@available(iOS 27.1, *)
@MainActor @Observable
final class DuoCoverController {
    private static let preferenceKey = "inkandecho.showDuoCover"

    private enum PermissionIntent {
        case requesting(UUID)
        case granted
    }

    private(set) var policy = DuoCoverPolicy()
    private(set) var isEnabled: Bool
    private(set) var book: Book?
    private(set) var cameraFailed = false
    private(set) var hasObservedHinge = false
    private var accessoryRegistration: UUID?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let camera: any DuoCoverCapturing
    @ObservationIgnored private let authorization: () -> DuoCoverPolicy.Authorization
    @ObservationIgnored private let powerRestriction: () -> DuoCoverPolicy.PowerRestriction?
    @ObservationIgnored private let requestAccess: (@escaping @MainActor @Sendable (Bool) -> Void) -> Void
    @ObservationIgnored private weak var probe: (any DuoCoverWindowProbe)?
    @ObservationIgnored private var lastAttachmentID: UUID?
    @ObservationIgnored private var cameraInterrupted = false
    @ObservationIgnored private var currentRun: UUID?
    @ObservationIgnored private var confirmedAvailability = false
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var didRetryCamera = false
    @ObservationIgnored private var scenePhase = ScenePhase.inactive
    @ObservationIgnored private var fullyOpen = false
    private var permissionIntent: PermissionIntent?

    init(
        defaults: UserDefaults = .standard,
        camera: any DuoCoverCapturing = DuoCoverCamera(),
        probe: (any DuoCoverWindowProbe)? = nil,
        authorization: @escaping () -> DuoCoverPolicy.Authorization = { DuoCoverController.cameraAuthorization() },
        powerRestriction: @escaping () -> DuoCoverPolicy.PowerRestriction? = { .current() },
        requestAccess: @escaping (@escaping @MainActor @Sendable (Bool) -> Void) -> Void = { completion in
            AVCaptureDevice.requestAccess(for: .video) { @Sendable granted in
                Task { @MainActor in completion(granted) }
            }
        }
    ) {
        self.defaults = defaults
        self.camera = camera
        self.probe = probe
        self.authorization = authorization
        self.powerRestriction = powerRestriction
        self.requestAccess = requestAccess
        isEnabled = defaults.bool(forKey: Self.preferenceKey)
    }

    var accessoryRegistrations: [UUID] { accessoryRegistration.map { [$0] } ?? [] }
    var showsSettingsSection: Bool { hasObservedHinge && WindowProbe.ProbeView.hasCameraHardware }
    var isRequestingPermission: Bool { permissionIntent != nil }

    func setBook(_ book: Book?) {
        self.book = book
        refresh()
    }

    fileprivate func setProbe(_ probe: WindowProbe.ProbeView) {
        if probe.window != nil {
            self.probe = probe
        } else if self.probe === probe {
            self.probe = nil
        } else {
            return
        }
        refresh()
    }

    fileprivate func geometryChanged(_ probe: WindowProbe.ProbeView) {
        if self.probe === probe { refresh() }
    }

    func detach() {
        probe = nil
        scenePhase = .inactive
        fullyOpen = false
        refresh()
    }

    func hingeChanged(_ hinge: DuoHingeSnapshot) {
        if hinge.isAvailable && !hasObservedHinge { hasObservedHinge = true }
        guard fullyOpen != hinge.isFullyOpen else { return }
        fullyOpen = hinge.isFullyOpen
        refresh()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        scenePhase = phase
        refresh()
    }

    func sceneActivationChanged(_ notification: Notification, phase: ScenePhase) {
        guard let scene = notification.object as? UIWindowScene, scene === probe?.windowScene else { return }
        scenePhaseChanged(phase)
    }

    func refresh() {
        let attachmentID = probe?.attachmentID
        let activation = probe?.activationState
        var nextPolicy = policy
        nextPolicy.isFullScreenOnOpenDuo = fullyOpen && probe?.fillsInnerDisplay == true
        nextPolicy.isSceneActive = scenePhase == .active && activation == .foregroundActive
        nextPolicy.hasBook = book != nil
        nextPolicy.powerRestriction = powerRestriction()
        nextPolicy.authorization = authorization()

        if lastAttachmentID != attachmentID {
            permissionIntent = nil
            stopCapture()
            resetCameraRecovery()
        } else if nextPolicy.isSceneActive && !policy.isSceneActive {
            // Only activation of the attached scene automatically retries an interruption.
            cameraInterrupted = false
            nextPolicy.systemRejectedAccessory = false
        }
        lastAttachmentID = attachmentID
        if !nextPolicy.isFullScreenOnOpenDuo {
            // An unconfirmed accessory stays suspended through transient
            // deactivation. Leaving the eligible posture starts a new attempt.
            nextPolicy.systemRejectedAccessory = false
        }
        if !nextPolicy.isSceneActive || !nextPolicy.isFullScreenOnOpenDuo {
            resetCameraRecovery()
        }
        if policy != nextPolicy { policy = nextPolicy }
        // The permission alert may briefly deactivate the scene. It can finish
        // there, but an enable request never survives leaving the eligible window.
        if !policy.showsSetting || !policy.hasBook || policy.powerRestriction != nil || scenePhase == .background
            || activation == .background || policy.authorization == .denied || policy.authorization == .restricted {
            permissionIntent = nil
        }
        if isEnabled && policy.mustTurnOff {
            storeEnabled(false)
            resetCameraRecovery()
        }
        if case .granted = permissionIntent, policy.enableAction == .enable {
            permissionIntent = nil
            enableCapture()
        }
        updateCapture()
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            permissionIntent = nil
            cameraInterrupted = false
            policy.systemRejectedAccessory = false
            resetCameraRecovery()
            storeEnabled(false)
            updateCapture()
            return
        }

        refresh()
        guard !isRequestingPermission else { return }
        switch policy.enableAction {
        case .ignore: break
        case .enable:
            enableCapture()
            updateCapture()
        case .requestPermission:
            let request = UUID()
            permissionIntent = .requesting(request)
            requestAccess { [weak self] granted in
                guard let self, case let .requesting(pending) = self.permissionIntent, pending == request else { return }
                self.permissionIntent = granted ? .granted : nil
                self.refresh()
            }
        }
    }

    func accessoryAvailabilityChanged(_ available: Bool, registration: UUID) {
        guard accessoryRegistration == registration else { return }
        refresh()
        guard accessoryRegistration == registration else { return }
        if available {
            confirmedAvailability = true
            confirmationTask?.cancel()
            confirmationTask = nil
        } else if confirmedAvailability { rejectAccessory() }
    }

    func accessoryEnabledChanged(_ enabled: Bool, registration: UUID) {
        guard !enabled, accessoryRegistration == registration else { return }
        refresh()
        if accessoryRegistration == registration { rejectAccessory() }
    }

    private func enableCapture() {
        cameraInterrupted = false
        resetCameraRecovery()
        storeEnabled(true)
    }

    private func storeEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.preferenceKey)
    }

    private func updateCapture() {
        guard !cameraInterrupted, !cameraFailed, policy.shouldCapture(isEnabled: isEnabled) else {
            stopCapture()
            return
        }
        guard currentRun == nil else { return }
        let run = UUID()
        currentRun = run
        camera.start(run) { @Sendable [weak self] event in
            Task { @MainActor in self?.captureEvent(event, run: run) }
        }
    }

    func captureEvent(_ event: DuoCoverCaptureEvent, run: UUID) {
        guard currentRun == run else { return }
        refresh()
        guard currentRun == run else { return }

        switch event {
        case .started:
            guard accessoryRegistration == nil else { return }
            accessoryRegistration = run
            confirmationTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.confirmationTimedOut(run)
            }
        case .interrupted:
            cameraInterrupted = true
            stopCapture()
        case .failed:
            captureFailed()
        }
    }

    func confirmationTimedOut(_ run: UUID) {
        guard accessoryRegistration == run, !confirmedAvailability else { return }
        refresh()
        if currentRun == run { rejectAccessory() }
    }

    private func captureFailed() {
        cameraFailed = true
        stopCapture()
        guard !didRetryCamera else { return }
        didRetryCamera = true
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            self.cameraFailed = false
            self.refresh()
        }
    }

    private func rejectAccessory() {
        policy.systemRejectedAccessory = true
        stopCapture()
    }

    private func resetCameraRecovery() {
        retryTask?.cancel()
        retryTask = nil
        didRetryCamera = false
        if cameraFailed { cameraFailed = false }
    }

    private func stopCapture() {
        guard let run = currentRun else { return }
        currentRun = nil
        accessoryRegistration = nil
        confirmedAvailability = false
        confirmationTask?.cancel()
        confirmationTask = nil
        camera.stop(run)
    }

    private static func cameraAuthorization() -> DuoCoverPolicy.Authorization {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: .undetermined
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
    }
}

@available(iOS 27.1, *)
private struct WindowProbe: UIViewRepresentable {
    let cover: DuoCoverController

    func makeUIView(context: Context) -> ProbeView { ProbeView(cover: cover) }
    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView, DuoCoverWindowProbe {
        private weak var cover: DuoCoverController?
        private weak var observedWindow: UIWindow?
        private weak var observedScene: UIWindowScene?
        private var observedAttachment = UUID()
        private var geometryObservation: NSKeyValueObservation?
        private var hingeInteraction: UIHingeInteraction?

        init(cover: DuoCoverController) {
            self.cover = cover
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            // UIKit delivers the initial state on attachment, even when the
            // hinge has not moved since the app opened on the outer display.
            let interaction = UIHingeInteraction { @MainActor @Sendable [weak self] _, update in
                let hinge = update.hinge
                let angle = hinge.map { Double($0.angle) * 180 / .pi }
                DuoHingeSnapshot(
                    isAvailable: hinge != nil,
                    isFullyOpen: hinge?.status == .fullyOpen,
                    suggestsTent: hinge?.status == .closed && (angle ?? 0) > 0,
                    angle: angle ?? 180
                ).deliver { [weak self] snapshot in
                    guard let self, self.window != nil else { return }
                    self.cover?.hingeChanged(snapshot)
                }
            }
            interaction.isEnabled = false
            hingeInteraction = interaction
            addInteraction(interaction)
        }

        required init?(coder: NSCoder) { nil }

        var windowScene: UIWindowScene? { window?.windowScene }
        var activationState: UIScene.ActivationState? { windowScene?.activationState }

        var attachmentID: UUID? {
            observeGeometry()
            return windowScene == nil ? nil : observedAttachment
        }

        static var hasCameraHardware: Bool {
            #if targetEnvironment(simulator)
            return false
            #else
            return true
            #endif
        }

        var fillsInnerDisplay: Bool {
            guard Self.hasCameraHardware, let window, let scene = window.windowScene,
                  !scene.effectiveGeometry.isInteractivelyResizing,
                  !reservedRegions(kind: .division, options: .includeInactive).isEmpty else { return false }
            let screenSpace = scene.screen.coordinateSpace
            let windowFrame = window.convert(window.bounds, to: screenSpace)
            // One screen pixel tolerates rounding during coordinate conversion.
            let bounds = screenSpace.bounds.insetBy(dx: 1 / scene.screen.scale, dy: 1 / scene.screen.scale)
            guard windowFrame.contains(bounds) else { return false }
            // Also reject a compatibility resize whose logical screen now
            // matches the window but retains the physical panel's extent.
            let nativeBounds = scene.screen.nativeBounds
            let nativeFrame = window.convert(window.bounds, to: scene.screen.fixedCoordinateSpace)
            let scale = scene.screen.nativeScale
            return nativeFrame.width * scale >= nativeBounds.width - 1
                && nativeFrame.height * scale >= nativeBounds.height - 1
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Re-enabling requests the current state after attachment.
            hingeInteraction?.isEnabled = window != nil
            observeGeometry()
            publish()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            observeGeometry()
            publish()
        }

        private func observeGeometry() {
            let scene = windowScene
            guard observedWindow !== window || observedScene !== scene else { return }
            observedWindow = window
            observedScene = scene
            observedAttachment = UUID()
            geometryObservation?.invalidate()
            let attachment = observedAttachment
            geometryObservation = scene?.observe(\.effectiveGeometry) { @Sendable [weak self] _, _ in
                DispatchQueue.main.async {
                    guard let self, self.observedAttachment == attachment,
                          self.window === self.observedWindow, self.windowScene === self.observedScene else { return }
                    self.cover?.geometryChanged(self)
                }
            }
        }

        private func publish() {
            // UIKit can move or lay out this view during a SwiftUI update.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cover?.setProbe(self)
            }
        }
    }
}

@available(iOS 27.1, *)
private struct DuoBookCover: View {
    let book: Book
    private let shifts: [CGSize] = [
        .zero, CGSize(width: 3, height: 2), CGSize(width: -2, height: 3),
        CGSize(width: -3, height: -2), CGSize(width: 2, height: -3)
    ]

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.periodic(from: .now, by: 180)) { timeline in
                let shift = shifts[Int(timeline.date.timeIntervalSinceReferenceDate / 180) % shifts.count]
                VStack(spacing: 12) {
                    Text("Now reading")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    if let data = book.coverImageData, let image = Image(platformData: data) {
                        image.resizable()
                            .scaledToFit()
                            .frame(maxHeight: geometry.size.height * 0.6)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "book.closed")
                            .font(.system(size: 56, weight: .light))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(book.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(3)
                    if !book.author.isEmpty {
                        Text(book.author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340, maxHeight: geometry.size.height * 0.86)
                .padding(.horizontal, 20)
                .offset(shift)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .background { Color.black.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
    }
}
#endif
