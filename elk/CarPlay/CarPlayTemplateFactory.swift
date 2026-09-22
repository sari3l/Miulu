#if os(iOS)
import CarPlay
import UIKit

@MainActor
enum CarPlayTemplateFactory {
    // Bound work and obey the head unit's limit, including action rows.
    static var rowLimit: Int { min(100, CPListTemplate.maximumItemCount) }

    static func list(_ title: String, symbol: String, emptyMessage: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        template.emptyViewTitleVariants = [emptyMessage]
        template.emptyViewSubtitleVariants = ["可在停车后使用 iPhone 管理音乐。"]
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

    static func tracks(_ tracks: [Track], player: PlayerController, playAll: Bool,
                       select: @escaping (Track) -> Void) -> [CPListSection] {
        guard !tracks.isEmpty else { return [] }
        var items: [CPListItem] = []
        if playAll, let first = tracks.first {
            items.append(action("播放全部", detail: "\(tracks.count) 首", symbol: "play.fill") {
                select(first)
            })
        }
        for track in tracks.prefix(max(0, rowLimit - items.count)) {
            let item = action(MusicDisplayText.simplified(track.name),
                              detail: MusicDisplayText.simplified(track.artistName), symbol: "music.note") {
                select(track)
            }
            item.isPlaying = player.currentTrack?.libraryIdentity == track.libraryIdentity
            item.userInfo = track.libraryIdentity
            item.playingIndicatorLocation = .trailing
            items.append(item)
        }
        // The entire collection still goes into the player; only browsing is capped.
        let header = tracks.count + (playAll ? 1 : 0) > rowLimit ? "显示前 \(rowLimit - (playAll ? 1 : 0)) 首" : nil
        return [CPListSection(items: items, header: header, sectionIndexTitle: nil)]
    }
}
#endif
