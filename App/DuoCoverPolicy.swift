import Foundation

struct DuoCoverPolicy: Equatable {
    enum Authorization: Equatable {
        case undetermined, authorized, denied, restricted
    }

    enum EnableAction: Equatable {
        case ignore, requestPermission, enable
    }

    enum PowerRestriction: Equatable {
        case lowPower, thermal

        static func current(_ process: ProcessInfo = .processInfo) -> Self? {
            restriction(lowPower: process.isLowPowerModeEnabled, thermalState: process.thermalState)
        }

        static func restriction(lowPower: Bool, thermalState: ProcessInfo.ThermalState) -> Self? {
            if lowPower { return .lowPower }
            switch thermalState {
            case .nominal, .fair: return nil
            case .serious, .critical: return .thermal
            @unknown default: return .thermal
            }
        }
    }

    var isFullScreenOnOpenDuo = false
    var isSceneActive = false
    var hasBook = false
    var systemRejectedAccessory = false
    var authorization = Authorization.undetermined
    var powerRestriction: PowerRestriction?

    // The system callback also depends on capture already running. Before
    // opt-in we use local window eligibility to offer the switch safely.
    var showsSetting: Bool { isFullScreenOnOpenDuo && !systemRejectedAccessory }

    var canUseCamera: Bool { showsSetting && isSceneActive && hasBook && powerRestriction == nil }

    var enableAction: EnableAction {
        guard canUseCamera else { return .ignore }
        switch authorization {
        case .undetermined: return .requestPermission
        case .authorized: return .enable
        case .denied, .restricted: return .ignore
        }
    }

    func shouldCapture(isEnabled: Bool) -> Bool {
        isEnabled && canUseCamera && authorization == .authorized
    }

    var mustTurnOff: Bool { powerRestriction != nil || authorization != .authorized }

    func unavailableReason(cameraFailed: Bool) -> String? {
        if powerRestriction == .lowPower { return "Unavailable in Low Power Mode." }
        if powerRestriction == .thermal { return "Unavailable until the phone cools down." }
        if authorization == .denied { return "Allow camera access in iOS Settings to show the cover." }
        if authorization == .restricted { return "Camera access is restricted on this iPhone." }
        if !isFullScreenOnOpenDuo { return "Open Echoleaf full screen on the inner display to show the cover." }
        if !hasBook { return "Open a book to show its cover." }
        if systemRejectedAccessory { return "The outside screen is temporarily unavailable." }
        if cameraFailed { return "The camera is temporarily unavailable. Echoleaf will try again." }
        return nil
    }
}
