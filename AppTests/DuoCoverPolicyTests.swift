import Foundation
import XCTest
@testable import InkAndEcho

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
