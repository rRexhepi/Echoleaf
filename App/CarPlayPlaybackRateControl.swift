#if os(iOS) && !targetEnvironment(macCatalyst)
import CarPlay
import Observation
import UIKit

@MainActor
final class CarPlayPlaybackRateControl {
    private let audio: AudioCoordinator
    private let scale: CGFloat
    private let locale: Locale
    private let onRateChange: @MainActor () -> Void

    private(set) lazy var button = makeButton()

    init(
        audio: AudioCoordinator, scale: CGFloat, locale: Locale = .autoupdatingCurrent,
        onRateChange: @escaping @MainActor () -> Void
    ) {
        self.audio = audio
        self.scale = max(1, scale)
        self.locale = locale
        self.onRateChange = onRateChange
        observeRate()
    }

    func cycleRate() {
        let rates = AudioCoordinator.playbackRates
        audio.setPlaybackRate(rates.first { $0 > audio.engine.rate } ?? rates[0])
    }

    private func observeRate() {
        withObservationTracking {
            _ = audio.engine.rate
        } onChange: { @Sendable [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeRate()
                self.button = self.makeButton()
                self.onRateChange()
            }
        }
    }

    private func makeButton() -> CPNowPlayingImageButton {
        // Show the selected rate independently of the Now Playing clock,
        // which has a live playback rate of zero while paused.
        let image = Self.renderRate(audio.engine.rate, scale: scale, locale: locale)
        let button = CPNowPlayingImageButton(image: image) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.cycleRate() }
        }
        // CarPlay can copy the supplied image and drop its UIKit label.
        button.accessibilityLabel = image.accessibilityLabel
        button.image?.accessibilityLabel = image.accessibilityLabel
        return button
    }

    static func renderRate(_ rate: Float, scale: CGFloat, locale: Locale) -> UIImage {
        let multiplier = rate.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
        let label = "\(multiplier)×" as NSString
        let size = CPNowPlayingButtonMaximumImageSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let font = UIFont.systemFont(ofSize: size.height, weight: .bold, width: .condensed)
        let textSize = label.size(withAttributes: [.font: font])
        let fit = min((size.width - 1) / textSize.width, (size.height - 1) / textSize.height)
        let fittedFont = font.withSize(font.pointSize * fit)
        let attributes: [NSAttributedString.Key: Any] = [.font: fittedFont, .foregroundColor: UIColor.black]
        let labelSize = label.size(withAttributes: attributes)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            label.draw(at: CGPoint(x: (size.width - labelSize.width) / 2, y: (size.height - labelSize.height) / 2),
                       withAttributes: attributes)
        }.withRenderingMode(.alwaysTemplate)
        image.accessibilityLabel = "Playback speed \(label)"
        return image
    }
}
#endif
