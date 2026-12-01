#if os(iOS)
import CarPlay
import UIKit

@MainActor
enum CarPlayTemplateFactory {
    // Bound work and obey the head unit's limit, including action rows.
    static var rowLimit: Int { min(100, CPListTemplate.maximumItemCount) }

    static func list(_ title: String, symbol: String, emptyMessage: String, header: CPListTemplateDetailsHeader? = nil) -> CPListTemplate {
        let template: CPListTemplate
        if let header {
            template = CPListTemplate(title: nil, listHeader: header, sections: [], assistantCellConfiguration: nil)
        } else {
            template = CPListTemplate(title: title, sections: [])
        }
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        template.emptyViewTitleVariants = [emptyMessage]
        template.emptyViewSubtitleVariants = []
        return template
    }

    static func action(_ title: String, detail: String? = nil, symbol: String,
                       disclosure: Bool = false, perform: @escaping () -> Void) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail, image: UIImage(systemName: symbol))
        item.accessoryType = disclosure ? .disclosureIndicator : .none
        item.handler = { _, completion in
            defer { completion() }
            perform()
        }
        return item
    }

    static func tracks(_ tracks: [Track], player: PlayerController, artwork: CarPlayArtworkLoader, scale: CGFloat,
                       select: @escaping (Track) -> Void) -> [CPListSection] {
        guard !tracks.isEmpty else { return [] }
        var items: [CPListItem] = []
        for track in tracks.prefix(rowLimit) {
            let item = action(MusicDisplayText.simplified(track.name),
                              detail: MusicDisplayText.simplified(track.artistName), symbol: "music.note") {
                select(track)
            }
            item.isPlaying = player.currentTrack?.libraryIdentity == track.libraryIdentity
            item.userInfo = track.libraryIdentity
            item.playingIndicatorLocation = .trailing
            artwork.load(track.coverURL, size: CPListItem.maximumImageSize.width, scale: scale) { [weak item] in
                item?.setImage($0)
            }
            items.append(item)
        }
        // The entire collection still goes into the player; only browsing is capped.
        let header = tracks.count > rowLimit ? "显示前 \(rowLimit) 首" : nil
        return [CPListSection(items: items, header: header, sectionIndexTitle: nil)]
    }
}
#endif
