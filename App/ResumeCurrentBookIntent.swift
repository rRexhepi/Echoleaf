import AppIntents
import Observation

struct ResumeCurrentBookIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume current book"
    static let description = IntentDescription(
        "Opens your last book at your saved place and continues its audiobook if it was playing."
    )

    // The legacy witness keeps the intent in the foreground before iOS 26.
    static let openAppWhenRun = true

    @available(iOS 26.0, macCatalyst 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    nonisolated func perform() async throws -> some IntentResult {
        await MainActor.run { ResumeCurrentBookRouter.shared.request() }
        return .result()
    }
}

struct EcholeafShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ResumeCurrentBookIntent(),
            phrases: [
                "Resume my book in \(.applicationName)",
                "Continue reading in \(.applicationName)",
            ],
            shortTitle: "Resume Book",
            systemImageName: "book"
        )
    }
}

/// Holds the request until an active library scene can navigate, including
/// when the intent runs before the library has appeared.
@MainActor @Observable
final class ResumeCurrentBookRouter {
    static let shared = ResumeCurrentBookRouter()
    private(set) var isPending = false

    private init() {}

    func request() { isPending = true }

    func consume() -> Bool {
        guard isPending else { return false }
        isPending = false
        return true
    }
}
