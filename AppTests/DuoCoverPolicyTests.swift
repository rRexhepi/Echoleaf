import Foundation
import InkAndEchoCore
import XCTest
@testable import InkAndEcho

#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import os
import UIKit
#endif

final class DuoCoverPolicyTests: XCTestCase {
    func testOnlyOffersSettingInAnEligibleWindow() {
        XCTAssertFalse(DuoCoverPolicy().showsSetting)
        var policy = eligiblePolicy
        XCTAssertTrue(policy.showsSetting)
        policy.systemRejectedAccessory = true
        XCTAssertFalse(policy.showsSetting)
        XCTAssertFalse(policy.shouldCapture(isEnabled: true))
        XCTAssertEqual(policy.enableAction, .ignore)
    }

    func testCameraRequiresOptInAndAuthorization() {
        var policy = eligiblePolicy
        XCTAssertEqual(policy.enableAction, .requestPermission)
        XCTAssertFalse(policy.shouldCapture(isEnabled: false))
        XCTAssertFalse(policy.shouldCapture(isEnabled: true))

        policy.authorization = .authorized
        XCTAssertEqual(policy.enableAction, .enable)
        XCTAssertFalse(policy.shouldCapture(isEnabled: false))
        XCTAssertTrue(policy.shouldCapture(isEnabled: true))

        for authorization in [DuoCoverPolicy.Authorization.denied, .restricted] {
            policy.authorization = authorization
            XCTAssertEqual(policy.enableAction, .ignore)
            XCTAssertFalse(policy.shouldCapture(isEnabled: true))
            XCTAssertTrue(policy.mustTurnOff)
        }
    }

    func testTemporaryUnavailabilityExplainsSuspensionWithoutRevokingOptIn() {
        var policy = eligiblePolicy
        policy.authorization = .authorized
        XCTAssertNotNil(policy.unavailableReason(cameraFailed: true))
        policy.systemRejectedAccessory = true
        XCTAssertNotNil(policy.unavailableReason(cameraFailed: false))
        XCTAssertFalse(policy.shouldCapture(isEnabled: true))
        XCTAssertFalse(policy.mustTurnOff)

        policy.systemRejectedAccessory = false
        policy.isFullScreenOnOpenDuo = false
        XCTAssertNotNil(policy.unavailableReason(cameraFailed: false))
        XCTAssertFalse(policy.shouldCapture(isEnabled: true))
        policy.isFullScreenOnOpenDuo = true
        XCTAssertTrue(policy.shouldCapture(isEnabled: true))
        XCTAssertNil(policy.unavailableReason(cameraFailed: false))
    }

    func testBackgroundFoldingAndBookDeletionSuspendCaptureAndBlockPermission() {
        let unavailableWindows = [
            DuoCoverPolicy(isFullScreenOnOpenDuo: true, isSceneActive: false, hasBook: true),
            DuoCoverPolicy(isFullScreenOnOpenDuo: false, isSceneActive: true, hasBook: true),
            DuoCoverPolicy(isFullScreenOnOpenDuo: true, isSceneActive: true, hasBook: false)
        ]
        for var policy in unavailableWindows {
            XCTAssertEqual(policy.enableAction, .ignore)
            policy.authorization = .authorized
            XCTAssertFalse(policy.shouldCapture(isEnabled: true))
            XCTAssertFalse(policy.mustTurnOff)
        }
    }

    func testLowPowerAndThermalRestrictionsTurnOffCaptureAndOptIn() {
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
            for lowPowerMode in [false, true] {
                var policy = eligiblePolicy
                policy.powerRestriction = .restriction(lowPower: lowPowerMode, thermalState: state)
                let blocked = lowPowerMode || state == .serious || state == .critical
                XCTAssertEqual(policy.enableAction, blocked ? .ignore : .requestPermission)
                policy.authorization = .authorized
                XCTAssertEqual(policy.shouldCapture(isEnabled: true), !blocked)
                XCTAssertEqual(policy.mustTurnOff, blocked)
            }
        }
    }

    private var eligiblePolicy: DuoCoverPolicy {
        DuoCoverPolicy(isFullScreenOnOpenDuo: true, isSceneActive: true, hasBook: true)
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
final class DuoCoverCameraTests: XCTestCase {
    override func setUpWithError() throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("The outside cover requires iOS 27.1") }
    }

    @available(iOS 27.1, *)
    func testAVFoundationErrorsDistinguishInterruptionsFromFailures() {
        let interruptions: [AVError.Code] = [
            .deviceInUseByAnotherApplication, .sessionWasInterrupted, .mediaServicesWereReset
        ]
        for code in interruptions {
            let error = NSError(domain: AVFoundationErrorDomain, code: code.rawValue)
            XCTAssertEqual(DuoCoverCamera.event(for: error), .interrupted)
        }

        let failure = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue)
        let unrelated = NSError(domain: NSCocoaErrorDomain, code: AVError.Code.sessionWasInterrupted.rawValue)
        XCTAssertEqual(DuoCoverCamera.event(for: failure), .failed)
        XCTAssertEqual(DuoCoverCamera.event(for: unrelated), .failed)
        XCTAssertEqual(DuoCoverCamera.event(for: nil), .failed)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testUnsuccessfulStartupReportsExactlyOneTerminalEvent() async {
        let cases: [(AVError.Code?, DuoCoverCaptureEvent)] = [
            (nil, .failed), (.mediaServicesWereReset, .interrupted)
        ]
        for (startupError, expectedEvent) in cases {
            let queue = DispatchQueue(label: "DuoCoverCameraTests.startup")
            let session = CameraSessionStub(startsRunning: false, startupError: startupError)
            let camera = DuoCoverCamera(queue: queue, makeSession: { session }, cameraIsAllowed: { true })
            let events = OSAllocatedUnfairLock(initialState: [DuoCoverCaptureEvent]())

            camera.start(UUID()) { event in events.withLock { $0.append(event) } }

            // Startup can enqueue its terminal report behind the first barrier.
            queue.sync {}
            queue.sync {
                XCTAssertEqual(events.withLock { $0 }, [expectedEvent])
                XCTAssertEqual(session.stopCount, 1)
            }
        }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testStaleFinishAndStopLeaveTheNewAttemptRunning() async {
        let queue = DispatchQueue(label: "DuoCoverCameraTests.attempts")
        let oldSession = CameraSessionStub()
        let newSession = CameraSessionStub()
        let sessions = OSAllocatedUnfairLock(initialState: [oldSession, newSession])
        let camera = DuoCoverCamera(queue: queue, makeSession: {
            let session: CameraSessionStub? = sessions.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            return session
        }, cameraIsAllowed: { true })
        let oldAttempt = UUID()
        let newAttempt = UUID()
        let oldEvents = OSAllocatedUnfairLock(initialState: [DuoCoverCaptureEvent]())
        let newEvents = OSAllocatedUnfairLock(initialState: [DuoCoverCaptureEvent]())

        camera.start(oldAttempt) { event in oldEvents.withLock { $0.append(event) } }
        queue.sync {}

        // Deliver the old session's interruption after requesting the new ID
        // while the old session still has its notification observer installed.
        queue.suspend()
        camera.start(newAttempt) { event in newEvents.withLock { $0.append(event) } }
        NotificationCenter.default.post(name: AVCaptureSession.wasInterruptedNotification, object: oldSession)
        queue.resume()
        queue.sync {}

        camera.stop(oldAttempt)
        queue.sync {
            XCTAssertEqual(oldEvents.withLock { $0 }, [.started])
            XCTAssertEqual(newEvents.withLock { $0 }, [.started])
            XCTAssertEqual(oldSession.stopCount, 1)
            XCTAssertTrue(newSession.isRunning)
            XCTAssertEqual(newSession.stopCount, 0)
        }

        NotificationCenter.default.post(name: AVCaptureSession.wasInterruptedNotification, object: newSession)
        queue.sync {
            XCTAssertEqual(newEvents.withLock { $0 }, [.started, .interrupted])
            XCTAssertFalse(newSession.isRunning)
            XCTAssertEqual(newSession.stopCount, 1)
        }
    }
}

// Session state is accessed only on the injected camera queue.
private final class CameraSessionStub: NSObject, DuoCoverCaptureSession, @unchecked Sendable {
    private let startsRunning: Bool
    private let startupError: AVError.Code?
    private(set) var isRunning = false
    private(set) var stopCount = 0
    var isInterrupted: Bool { false }

    init(startsRunning: Bool = true, startupError: AVError.Code? = nil) {
        self.startsRunning = startsRunning
        self.startupError = startupError
    }

    func startRunning() {
        isRunning = startsRunning
        if let startupError {
            let error = NSError(domain: AVFoundationErrorDomain, code: startupError.rawValue)
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification,
                object: self,
                userInfo: [AVCaptureSessionErrorKey: error]
            )
        }
    }

    func stopRunning() {
        stopCount += 1
        isRunning = false
    }
}

final class DuoCoverLifecycleTests: XCTestCase {
    override func setUpWithError() throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("The outside cover requires iOS 27.1") }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testPermissionGrantBeforeActivationWaitsForCurrentScene() async {
        let fixture = Fixture()
        fixture.cover.setEnabled(true)
        fixture.activation = .foregroundInactive

        fixture.grant()
        XCTAssertTrue(fixture.cover.isRequestingPermission)
        XCTAssertFalse(fixture.cover.isEnabled)
        XCTAssertTrue(fixture.camera.starts.isEmpty)

        fixture.activation = .foregroundActive
        fixture.refresh()
        XCTAssertFalse(fixture.cover.isRequestingPermission)
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertEqual(fixture.camera.starts.count, 1)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testPermissionGrantAfterActivationCommitsOnlyAfterTheCallback() async {
        let fixture = Fixture()
        fixture.cover.setEnabled(true)
        fixture.activation = .foregroundInactive
        fixture.refresh()
        fixture.activation = .foregroundActive
        fixture.refresh()
        XCTAssertTrue(fixture.cover.isRequestingPermission)
        XCTAssertFalse(fixture.cover.isEnabled)

        fixture.grant()
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertEqual(fixture.camera.starts.count, 1)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testLossCancelsPendingAndDeferredGrants() async {
        for loseWindow in [
            { (fixture: Fixture) in fixture.attachment = nil },
            { (fixture: Fixture) in fixture.attachment = UUID() },
            { (fixture: Fixture) in fixture.activation = .background },
            { (fixture: Fixture) in fixture.fullScreen = false }
        ] {
            for grantBeforeLoss in [false, true] {
                let fixture = Fixture()
                fixture.cover.setEnabled(true)
                fixture.activation = .foregroundInactive
                fixture.refresh()
                if grantBeforeLoss { fixture.grant() }
                loseWindow(fixture)
                // A grant must sample current conditions even if the geometry
                // or attachment event has not reached the controller yet.
                if grantBeforeLoss { fixture.refresh() } else { fixture.grant() }
                XCTAssertFalse(fixture.cover.isRequestingPermission)
                XCTAssertFalse(fixture.cover.isEnabled)

                if fixture.attachment == nil { fixture.attachment = UUID() }
                fixture.activation = .foregroundActive
                fixture.fullScreen = true
                fixture.refresh()
                XCTAssertFalse(fixture.cover.isRequestingPermission)
                XCTAssertFalse(fixture.cover.isEnabled)
                XCTAssertTrue(fixture.camera.starts.isEmpty)
            }
        }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testInterruptionDuringStartSettlesOnceAndPreservesConsent() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let first = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.interrupted, run: first)
        fixture.cover.captureEvent(.started, run: first)
        fixture.cover.captureEvent(.failed, run: first)
        for fullScreen in [false, true] {
            fixture.fullScreen = fullScreen
            fixture.refresh()
        }
        fixture.setFullyOpen(false)
        fixture.setFullyOpen(true)
        XCTAssertTrue(fixture.cover.policy.isSceneActive)
        XCTAssertEqual(fixture.camera.stops, [first])
        XCTAssertEqual(fixture.camera.starts, [first])
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertFalse(fixture.cover.cameraFailed)

        fixture.activation = .foregroundInactive
        fixture.refresh()
        fixture.activation = .foregroundActive
        fixture.refresh()
        let second = try XCTUnwrap(fixture.camera.starts.last)
        XCTAssertNotEqual(first, second)
        fixture.cover.captureEvent(.started, run: second)
        fixture.cover.captureEvent(.failed, run: first)
        XCTAssertEqual(fixture.cover.accessoryRegistrations, [second])
        fixture.cover.captureEvent(.failed, run: second)
        XCTAssertTrue(fixture.cover.cameraFailed)
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertEqual(fixture.camera.stops, [first, second])
    }

    @available(iOS 27.1, *)
    @MainActor
    func testStaleAvailabilityCannotConfirmOrRetryCapture() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let first = try XCTUnwrap(fixture.camera.starts.first)
        fixture.activation = .background
        fixture.refresh()
        fixture.activation = .foregroundActive
        fixture.refresh()
        let second = try XCTUnwrap(fixture.camera.starts.last)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
        fixture.cover.accessoryAvailabilityChanged(true, registration: second)
        fixture.cover.captureEvent(.started, run: second)
        fixture.cover.accessoryAvailabilityChanged(true, registration: first)
        fixture.cover.confirmationTimedOut(second)
        XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertEqual(fixture.camera.stops, [first, second])

        fixture.refresh()
        fixture.cover.accessoryAvailabilityChanged(true, registration: second)
        XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertEqual(fixture.camera.starts, [first, second])
        XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testLiveAvailabilityConfirmsAndThenStopsOnLossWithoutClearingConsent() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let run = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.started, run: run)
        fixture.cover.accessoryAvailabilityChanged(true, registration: run)
        fixture.cover.accessoryAvailabilityChanged(false, registration: UUID())
        fixture.cover.confirmationTimedOut(run)
        XCTAssertEqual(fixture.cover.accessoryRegistrations, [run])
        fixture.cover.accessoryAvailabilityChanged(false, registration: run)
        XCTAssertEqual(fixture.camera.stops, [run])
        XCTAssertTrue(fixture.cover.isEnabled)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testLiveAccessoryDisableStopsCaptureAndSuppressesIncidentalRetries() async throws {
        for confirmed in [false, true] {
            let fixture = Fixture(authorized: true, savedConsent: true)
            let run = try XCTUnwrap(fixture.camera.starts.first)
            fixture.cover.captureEvent(.started, run: run)
            if confirmed { fixture.cover.accessoryAvailabilityChanged(true, registration: run) }

            fixture.cover.accessoryEnabledChanged(false, registration: run)
            XCTAssertEqual(fixture.camera.stops, [run])
            XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
            XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
            XCTAssertTrue(fixture.cover.isEnabled)
            XCTAssertTrue(fixture.savedConsent)

            fixture.cover.accessoryEnabledChanged(false, registration: run)
            fixture.cover.accessoryAvailabilityChanged(true, registration: run)
            fixture.refresh()
            XCTAssertEqual(fixture.camera.starts, [run])
            XCTAssertEqual(fixture.camera.stops, [run])

            fixture.activation = .foregroundInactive
            fixture.refresh()
            XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
            XCTAssertEqual(fixture.camera.starts, [run])
            fixture.activation = .foregroundActive
            fixture.refresh()
            XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
            XCTAssertEqual(fixture.camera.starts.count, 2)
        }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testRefoldRetriesRejectedAccessoryInTheSameActiveScene() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let first = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.started, run: first)
        fixture.cover.accessoryEnabledChanged(false, registration: first)
        XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertTrue(fixture.cover.policy.isSceneActive)
        XCTAssertEqual(fixture.camera.stops, [first])

        fixture.setFullyOpen(false)
        XCTAssertTrue(fixture.cover.policy.isSceneActive)
        XCTAssertFalse(fixture.cover.policy.isFullScreenOnOpenDuo)
        XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertEqual(fixture.camera.starts, [first])

        fixture.setFullyOpen(true)
        XCTAssertTrue(fixture.cover.policy.isSceneActive)
        XCTAssertTrue(fixture.cover.policy.isFullScreenOnOpenDuo)
        XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertEqual(fixture.camera.starts.count, 2)
        let second = try XCTUnwrap(fixture.camera.starts.last)
        XCTAssertNotEqual(first, second)
        fixture.cover.captureEvent(.started, run: second)
        XCTAssertEqual(fixture.cover.accessoryRegistrations, [second])
    }

    @available(iOS 27.1, *)
    @MainActor
    func testRefoldRestoresEnableActionAfterRejectionAndPowerRecovery() async throws {
        for restriction in [DuoCoverPolicy.PowerRestriction.lowPower, .thermal] {
            let fixture = Fixture(authorized: true, savedConsent: true)
            let first = try XCTUnwrap(fixture.camera.starts.first)
            fixture.cover.captureEvent(.started, run: first)
            fixture.cover.accessoryEnabledChanged(false, registration: first)
            XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)

            fixture.powerRestriction = restriction
            fixture.refresh()
            XCTAssertFalse(fixture.cover.isEnabled)
            XCTAssertFalse(fixture.savedConsent)

            fixture.powerRestriction = nil
            fixture.refresh()
            XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
            XCTAssertEqual(fixture.cover.policy.enableAction, .ignore)

            fixture.setFullyOpen(false)
            fixture.setFullyOpen(true)
            XCTAssertTrue(fixture.cover.policy.isSceneActive)
            XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
            XCTAssertEqual(fixture.cover.policy.enableAction, .enable)
            XCTAssertFalse(fixture.cover.isEnabled)
            XCTAssertEqual(fixture.camera.starts, [first])

            fixture.cover.setEnabled(true)
            XCTAssertTrue(fixture.cover.isEnabled)
            XCTAssertEqual(fixture.camera.starts.count, 2)
        }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testAccessoryDisableBeforeGeometryUpdateStopsCaptureAndAllowsResume() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let run = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.started, run: run)

        fixture.fullScreen = false
        fixture.cover.accessoryEnabledChanged(false, registration: run)

        XCTAssertFalse(fixture.cover.policy.isFullScreenOnOpenDuo)
        XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertEqual(fixture.camera.stops, [run])
        XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertTrue(fixture.savedConsent)

        fixture.fullScreen = true
        fixture.refresh()
        XCTAssertEqual(fixture.camera.starts.count, 2)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testStaleAccessoryDisableLeavesNewRegistrationRunning() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let first = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.started, run: first)
        fixture.activation = .foregroundInactive
        fixture.refresh()
        fixture.activation = .foregroundActive
        fixture.refresh()
        let second = try XCTUnwrap(fixture.camera.starts.last)
        XCTAssertNotEqual(first, second)
        fixture.cover.captureEvent(.started, run: second)

        fixture.cover.accessoryEnabledChanged(false, registration: first)

        XCTAssertEqual(fixture.camera.stops, [first])
        XCTAssertEqual(fixture.cover.accessoryRegistrations, [second])
        XCTAssertFalse(fixture.cover.policy.systemRejectedAccessory)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testAccessoryEnableCannotSetConsentConfirmAvailabilityOrUnlockRetry() async throws {
        let disabled = Fixture()
        disabled.cover.accessoryEnabledChanged(true, registration: UUID())
        XCTAssertTrue(disabled.permissionCompletions.isEmpty)
        XCTAssertFalse(disabled.savedConsent)
        XCTAssertFalse(disabled.cover.isEnabled)
        XCTAssertTrue(disabled.camera.starts.isEmpty)

        let fixture = Fixture(authorized: true, savedConsent: true)
        let run = try XCTUnwrap(fixture.camera.starts.first)
        fixture.cover.captureEvent(.started, run: run)
        fixture.cover.accessoryEnabledChanged(true, registration: run)
        fixture.cover.confirmationTimedOut(run)
        XCTAssertEqual(fixture.camera.stops, [run])

        fixture.cover.accessoryEnabledChanged(true, registration: run)
        fixture.refresh()
        XCTAssertTrue(fixture.cover.policy.systemRejectedAccessory)
        XCTAssertEqual(fixture.camera.starts, [run])
        XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
    }

    @available(iOS 27.1, *)
    @MainActor
    func testTurningOffInvalidatesTheAttemptBeforeTheNextStart() async throws {
        for registered in [false, true] {
            let fixture = Fixture(authorized: true, savedConsent: true)
            let first = try XCTUnwrap(fixture.camera.starts.first)
            if registered { fixture.cover.captureEvent(.started, run: first) }

            fixture.cover.setEnabled(false)
            fixture.cover.captureEvent(.started, run: first)
            fixture.cover.accessoryAvailabilityChanged(true, registration: first)
            fixture.cover.accessoryEnabledChanged(false, registration: first)
            XCTAssertEqual(fixture.camera.stops, [first])
            XCTAssertTrue(fixture.cover.accessoryRegistrations.isEmpty)
            XCTAssertFalse(fixture.savedConsent)

            fixture.cover.setEnabled(true)
            let second = try XCTUnwrap(fixture.camera.starts.last)
            XCTAssertNotEqual(first, second)
            fixture.cover.captureEvent(.interrupted, run: first)
            fixture.cover.captureEvent(.started, run: second)
            XCTAssertEqual(fixture.cover.accessoryRegistrations, [second])
            XCTAssertEqual(fixture.camera.stops, [first])
        }
    }

    @available(iOS 27.1, *)
    @MainActor
    func testGeometryAndDetachmentStopStartingCaptureButPowerAndRevocationClearConsent() async throws {
        let fixture = Fixture(authorized: true, savedConsent: true)
        let first = try XCTUnwrap(fixture.camera.starts.last)
        fixture.fullScreen = false
        fixture.cover.captureEvent(.failed, run: first)
        XCTAssertEqual(fixture.camera.stops, [first])
        XCTAssertTrue(fixture.cover.isEnabled)
        XCTAssertFalse(fixture.cover.cameraFailed)

        fixture.fullScreen = true
        fixture.refresh()
        let second = try XCTUnwrap(fixture.camera.starts.last)
        XCTAssertNotEqual(first, second)
        fixture.attachment = nil
        fixture.refresh()
        XCTAssertEqual(fixture.camera.stops, [first, second])
        XCTAssertTrue(fixture.cover.isEnabled)

        for restriction in [DuoCoverPolicy.PowerRestriction.lowPower, .thermal] {
            let restricted = Fixture(authorized: true, savedConsent: true)
            restricted.powerRestriction = restriction
            restricted.refresh()
            XCTAssertFalse(restricted.cover.isEnabled)
            XCTAssertEqual(restricted.camera.stops, restricted.camera.starts)
        }
        let revoked = Fixture(authorized: true, savedConsent: true)
        revoked.authorization = .denied
        revoked.refresh()
        XCTAssertFalse(revoked.cover.isEnabled)
        XCTAssertEqual(revoked.camera.stops, revoked.camera.starts)
    }
}

@available(iOS 27.1, *)
@MainActor
private final class Fixture: DuoCoverWindowProbe {
    private static let preferenceKey = "inkandecho.showDuoCover"
    private let suite = "DuoCoverLifecycleTests.\(UUID())"
    let camera = RecordingCamera()
    var attachment: UUID? = UUID()
    var activation = UIScene.ActivationState.foregroundActive
    var fullScreen = true
    var windowScene: UIWindowScene? { nil }
    var activationState: UIScene.ActivationState? { attachment == nil ? nil : activation }
    var attachmentID: UUID? { attachment }
    var fillsInnerDisplay: Bool { attachment != nil && fullScreen }
    var authorization: DuoCoverPolicy.Authorization
    var powerRestriction: DuoCoverPolicy.PowerRestriction?
    private(set) var permissionCompletions: [@MainActor @Sendable (Bool) -> Void] = []
    private(set) lazy var cover = DuoCoverController(
        defaults: UserDefaults(suiteName: suite)!,
        camera: camera,
        probe: self,
        authorization: { [unowned self] in self.authorization },
        powerRestriction: { [unowned self] in self.powerRestriction },
        requestAccess: { [unowned self] in self.permissionCompletions.append($0) }
    )

    init(authorized: Bool = false, savedConsent: Bool = false) {
        authorization = authorized ? .authorized : .undetermined
        UserDefaults(suiteName: suite)?.set(savedConsent, forKey: Self.preferenceKey)
        cover.setBook(Book(title: "Test Book", author: "Test Author"))
        setFullyOpen(true)
        cover.scenePhaseChanged(.active)
    }

    func setFullyOpen(_ fullyOpen: Bool) {
        cover.hingeChanged(DuoHingeSnapshot(
            isAvailable: true, isFullyOpen: fullyOpen, suggestsTent: false, angle: fullyOpen ? 180 : 0
        ))
    }

    func refresh() { cover.refresh() }

    var savedConsent: Bool { UserDefaults(suiteName: suite)?.bool(forKey: Self.preferenceKey) == true }

    func grant() {
        guard !permissionCompletions.isEmpty else {
            XCTFail("Expected a camera permission request")
            return
        }
        authorization = .authorized
        permissionCompletions.removeFirst()(true)
    }

    deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
}

@MainActor
private final class RecordingCamera: DuoCoverCapturing {
    private(set) var starts: [UUID] = []
    private(set) var stops: [UUID] = []

    func start(_ id: UUID, report: @escaping @Sendable (DuoCoverCaptureEvent) -> Void) { starts.append(id) }
    func stop(_ id: UUID) { stops.append(id) }
}
#endif
