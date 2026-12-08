#if os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI

@available(iOS 27.1, *)
struct DuoCoverSettings: View {
    @Environment(DuoCoverController.self) private var cover: DuoCoverController?
    @Environment(\.appTheme) private var appTheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let cover, cover.policy.showsSetting {
            Section {
                Toggle("Show cover on the outside screen", isOn: Binding(
                    get: { cover.isEnabled },
                    set: { cover.setEnabled($0) }
                ))
                .disabled(cover.isRequestingPermission || (!cover.isEnabled && cover.policy.enableAction == .ignore))
                .accessibilityIdentifier("settings.duoOutsideCover")
                if cover.policy.authorization == .denied {
                    Button("Open Camera Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("iOS shows the outside cover only while Echoleaf is open full screen and the rear camera is running. Echoleaf uses the camera at its lowest setting. Nothing is recorded, saved or sent anywhere.")
                    Text("You may notice faster battery drain, a warm phone, and the green camera indicator with Echoleaf listed as using the camera. People nearby can see what you’re reading. The cover turns off in Low Power Mode or when the phone gets hot.")
                    if cover.policy.powerRestriction == .lowPower {
                        Text("Unavailable in Low Power Mode.")
                    } else if cover.policy.powerRestriction == .thermal {
                        Text("Unavailable until the phone cools down.")
                    } else if cover.policy.authorization == .denied {
                        Text("Allow camera access in iOS Settings to show the cover.")
                    } else if cover.policy.authorization == .restricted {
                        Text("Camera access is restricted on this iPhone.")
                    } else if !cover.policy.hasBook {
                        Text("Open a book to show its cover.")
                    } else if cover.cameraFailed {
                        Text("The camera stopped or couldn’t start. You can turn the cover on again here.")
                    }
                }
                .foregroundStyle(appTheme.secondary)
            }
            .appListRows(appTheme)
        }
    }
}
#endif
