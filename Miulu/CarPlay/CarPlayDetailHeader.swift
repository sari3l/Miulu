#if os(iOS)
import CarPlay
import UIKit

struct CarPlayDetailContent {
    let title: String
    let subtitle: String
    let artwork: String?
}

/// Uses CarPlay's media details header, keeping playback actions out of song rows.
@MainActor
final class CarPlayDetailHeader {
    private final class Actions {
        var play: (Bool) -> Void
        var revision = UUID()
        var artworkReference: String?

        init(play: @escaping (Bool) -> Void) { self.play = play }
    }

    private let artwork = CarPlayArtworkLoader()
    private let actions = NSMapTable<CPListTemplate, Actions>.weakToStrongObjects()

    // Register the header with the template at creation and keep its buttons stable
    // while asynchronous loading replaces their playback data and artwork.
    func makeTemplate(_ title: String, symbol: String, emptyMessage: String) -> CPListTemplate {
        let action = Actions(play: { _ in })
        let playButton = CPButton(image: UIImage(systemName: "play.fill")!) { _ in action.play(false) }
        playButton.title = "播放"
        let shuffleButton = CPButton(image: UIImage(systemName: "shuffle")!) { _ in action.play(true) }
        playButton.isEnabled = false
        shuffleButton.isEnabled = false
        let header = CPListTemplateDetailsHeader(
            thumbnail: CPThumbnailImage(image: UIImage(systemName: "music.note.list")!),
            title: title, subtitle: nil, actionButtons: [playButton, shuffleButton])
        let template = CarPlayTemplateFactory.list(title, symbol: symbol, emptyMessage: emptyMessage, header: header)
        actions.setObject(action, forKey: template)
        return template
    }

    func update(_ template: CPListTemplate, content: CarPlayDetailContent, count: Int?,
                scale: CGFloat, play: @escaping (_ shuffled: Bool) -> Void) {
        guard let action = actions.object(forKey: template), let header = template.listHeader else { return }
        action.play = play
        action.revision = UUID()
        if action.artworkReference != content.artwork {
            action.artworkReference = content.artwork
            header.thumbnail = CPThumbnailImage(image: UIImage(systemName: "music.note.list")!)
            header.wantsAdaptiveBackgroundStyle = false
        }
        header.actionButtons.forEach { $0.isEnabled = (count ?? 0) > 0 }
        let subtitle = [content.subtitle, count.map { "\($0) 首" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        header.title = MusicDisplayText.simplified(content.title)
        header.subtitle = MusicDisplayText.simplified(subtitle)
        // This action starts the collection from the beginning, rather than toggling
        // the current song. CarPlay combines its playback glyph with the first button.
        header.playbackConfiguration = CPPlaybackConfiguration(preferredPresentation: .audio,
            playbackAction: .play, elapsedTime: .zero, duration: .zero)
        let revision = action.revision
        artwork.load(content.artwork, size: CPListImageRowItemRowElement.maximumImageSize.width,
                     scale: scale) { [weak template, weak header, weak action] image in
            guard let template, let header, template.listHeader === header, action?.revision == revision else { return }
            header.thumbnail = CPThumbnailImage(image: image)
            header.wantsAdaptiveBackgroundStyle = true
        }
    }

    func cancel() {
        artwork.cancel()
    }
}
#endif
