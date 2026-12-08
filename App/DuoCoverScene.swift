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
            .background { WindowProbe(cover: cover).allowsHitTesting(false) }
            .onChange(of: books.first, initial: true) { _, book in cover.setBook(book) }
            .onHingeChange { @Sendable _, context in
                let fullyOpen = context.hinge?.status == .fullyOpen
                Task { @MainActor in cover.hingeChanged(fullyOpen: fullyOpen) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in cover.scenePhaseChanged(phase) }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)
                .receive(on: DispatchQueue.main)) { notification in
                    cover.sceneLostFocus(notification, phase: .inactive)
                }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)
                .receive(on: DispatchQueue.main)) { notification in
                    cover.sceneLostFocus(notification, phase: .background)
                }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: DispatchQueue.main)) { _ in cover.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in cover.refresh() }
            .onDisappear { cover.detach() }
            .sceneAccessory {
                CameraCaptureAccessory(isEnabled: Binding(
                    get: { cover.presentsAccessory },
                    set: { if !$0 { cover.setEnabled(false) } }
                )) {
                    if let book = cover.book {
                        DuoBookCover(book: book)
                    }
                }
                .onAvailabilityChange { @Sendable available in
                    Task { @MainActor in cover.accessoryAvailabilityChanged(available) }
                }
            }
    }
}

@available(iOS 27.1, *)
@MainActor @Observable
final class DuoCoverController {
    private static let preferenceKey = "inkandecho.showDuoCover"
    private(set) var policy = DuoCoverPolicy()
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: preferenceKey)
    private(set) var book: Book?
    private(set) var cameraFailed = false

    @ObservationIgnored private let camera = DuoCoverCamera()
    @ObservationIgnored private weak var probe: WindowProbe.ProbeView?
    @ObservationIgnored private var currentRun: UUID?
    @ObservationIgnored private var confirmedAvailability = false
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?
    @ObservationIgnored private var scenePhase = ScenePhase.inactive
    @ObservationIgnored private var fullyOpen = false
    private var permissionRequest: UUID?
    private var enableAfterAuthorization = false

    var presentsAccessory: Bool { policy.shouldCapture(isEnabled: isEnabled) }
    var isRequestingPermission: Bool { permissionRequest != nil || enableAfterAuthorization }

    func setBook(_ book: Book?) {
        self.book = book
        refresh()
    }

    fileprivate func setProbe(_ probe: WindowProbe.ProbeView) {
        self.probe = probe
        refresh()
    }

    func detach() {
        probe = nil
        scenePhase = .inactive
        fullyOpen = false
        refresh()
    }

    func hingeChanged(fullyOpen: Bool) {
        guard self.fullyOpen != fullyOpen else { return }
        self.fullyOpen = fullyOpen
        refresh()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        scenePhase = phase
        refresh()
    }

    func sceneLostFocus(_ notification: Notification, phase: ScenePhase) {
        guard let scene = notification.object as? UIWindowScene, scene === probe?.window?.windowScene else { return }
        scenePhaseChanged(phase)
    }

    func refresh() {
        var nextPolicy = policy
        nextPolicy.isFullScreenOnOpenDuo = fullyOpen && probe?.fillsInnerDisplay == true
        nextPolicy.isSceneActive = scenePhase == .active && probe?.window?.windowScene?.activationState == .foregroundActive
        nextPolicy.hasBook = book != nil
        nextPolicy.powerRestriction = .current()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: nextPolicy.authorization = .undetermined
        case .authorized: nextPolicy.authorization = .authorized
        case .denied: nextPolicy.authorization = .denied
        case .restricted: nextPolicy.authorization = .restricted
        @unknown default: nextPolicy.authorization = .restricted
        }

        if !nextPolicy.isSceneActive || !nextPolicy.isFullScreenOnOpenDuo {
            nextPolicy.systemRejectedAccessory = false
        }
        if policy != nextPolicy { policy = nextPolicy }
        // The permission alert may briefly deactivate the scene. It can finish
        // there, but an enable request never survives leaving the eligible window.
        if !policy.showsSetting || !policy.hasBook || policy.powerRestriction != nil || scenePhase == .background {
            permissionRequest = nil
            enableAfterAuthorization = false
        }
        if isEnabled && policy.mustTurnOff { storeEnabled(false) }
        if enableAfterAuthorization && policy.isSceneActive {
            enableAfterAuthorization = false
            if policy.enableAction == .enable { storeEnabled(true) }
        }
        updateCapture()
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            permissionRequest = nil
            enableAfterAuthorization = false
            storeEnabled(false)
            updateCapture()
            return
        }

        refresh()
        guard !isRequestingPermission else { return }
        switch policy.enableAction {
        case .ignore: break
        case .enable:
            cameraFailed = false
            storeEnabled(true)
            updateCapture()
        case .requestPermission:
            let request = UUID()
            permissionRequest = request
            AVCaptureDevice.requestAccess(for: .video) { @Sendable [weak self] granted in
                Task { @MainActor in
                    guard let self, self.permissionRequest == request else { return }
                    self.permissionRequest = nil
                    self.enableAfterAuthorization = granted
                    self.refresh()
                }
            }
        }
    }

    func accessoryAvailabilityChanged(_ available: Bool) {
        guard currentRun != nil else { return }
        if available {
            confirmedAvailability = true
            confirmationTask?.cancel()
            confirmationTask = nil
        } else if confirmedAvailability {
            refresh()
            if currentRun != nil { rejectAccessory() }
        }
    }

    private func storeEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
    }

    private func updateCapture() {
        guard presentsAccessory else {
            if currentRun != nil {
                currentRun = nil
                confirmedAvailability = false
                confirmationTask?.cancel()
                confirmationTask = nil
                camera.stop()
            }
            return
        }
        guard currentRun == nil else { return }
        let run = UUID()
        currentRun = run
        camera.start(run) { [weak self] started in
            Task { @MainActor in self?.captureStarted(started, run: run) }
        } didFail: { [weak self] in
            Task { @MainActor in self?.captureFailed(run) }
        }
    }

    private func captureStarted(_ started: Bool, run: UUID) {
        guard currentRun == run else { return }
        guard started else { captureFailed(run); return }
        guard !confirmedAvailability else { return }
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.currentRun == run else { return }
            self.rejectAccessory()
        }
    }

    private func captureFailed(_ run: UUID) {
        guard currentRun == run else { return }
        cameraFailed = true
        storeEnabled(false)
        refresh()
    }

    private func rejectAccessory() {
        policy.systemRejectedAccessory = true
        storeEnabled(false)
        updateCapture()
    }
}

@available(iOS 27.1, *)
private struct WindowProbe: UIViewRepresentable {
    let cover: DuoCoverController

    func makeUIView(context: Context) -> ProbeView { ProbeView(cover: cover) }
    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        private weak var cover: DuoCoverController?

        init(cover: DuoCoverController) {
            self.cover = cover
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        private static var hasCameraHardware: Bool {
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
            return windowFrame.contains(bounds)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            publish()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            publish()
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
