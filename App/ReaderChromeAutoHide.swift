import Foundation

/// The reader's controls show when a book opens and hide by themselves once:
/// on the first page turn of any kind (swipe, edge tap, key, read-along
/// follow) or after the text scrolls a quarter of the screen. The one-time
/// hint about the middle tap goes at the same moment, or on that tap.
struct ReaderChromeAutoHide: Equatable {
    private(set) var showsHint = false
    private(set) var hasHidden = false

    /// Opening the reader. The hint shows on the device's first book open.
    /// Returns true when it shows now, so the caller can record that.
    mutating func open(hintAlreadyShown: Bool) -> Bool {
        guard !hintAlreadyShown else { return false }
        showsHint = true
        return true
    }

    mutating func tappedMiddle() {
        showsHint = false
    }

    /// The reader moved on. Returns true when the controls hide now. With
    /// VoiceOver or Switch Control the controls stay, and a later move may
    /// still hide them once those are off.
    mutating func moved(assistiveTechnology: Bool) -> Bool {
        showsHint = false
        guard !hasHidden, !assistiveTechnology else { return false }
        hasHidden = true
        return true
    }

    /// Whether a change of the current page is a turn. Opening on the saved
    /// page and a reflow that keeps the same word are not; a turn driven by
    /// narration is, like the reader's own.
    static func isTurn(didRestoreProgress: Bool, isOpeningPage: Bool, isReflow: Bool, drivenByNarration: Bool) -> Bool {
        didRestoreProgress && !isOpeningPage && !isReflow
    }
}
