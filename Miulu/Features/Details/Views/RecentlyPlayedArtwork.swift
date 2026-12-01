import SwiftUI

struct RecentlyPlayedArtwork: View {
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    let entries: [LibraryEntryValue]

    var body: some View {
        let layout = RecentlyPlayedArtworkLayout.make(from: entries, snapshot: libraryRead)
        Group {
            if layout.tiles.isEmpty {
                ArtworkView(seed: "最近播放", cornerRadius: 10, targetSize: 900)
            } else {
                GeometryReader { geometry in
                    let unit = min(geometry.size.width, geometry.size.height) / CGFloat(layout.gridSize)
                    ZStack(alignment: .topLeading) {
                        ForEach(layout.tiles) { tile in
                            let side = CGFloat(tile.side) * unit
                            ArtworkView(seed: tile.artwork.title, url: tile.artwork.url,
                                        cornerRadius: 0, targetSize: max(1, side))
                                .frame(width: side, height: side)
                                .offset(x: CGFloat(tile.column) * unit, y: CGFloat(tile.row) * unit)
                                .help("\(tile.artwork.title) · 播放 \(tile.artwork.playCount) 次")
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最近播放封面，按播放次数分配面积")
    }
}
