import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct MusicShareItem: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let url: URL?
    var imageData: Data? = nil
    var sharesImage = false
    static func track(_ track: Track) -> Self {
        let snapshot = track.pendingCatalogSnapshotData.flatMap { try? JSONDecoder().decode(MusicTrackSnapshot.self, from: $0) }
            ?? UnifiedRecordingStore.snapshot(track)
        return Self(title: track.name, text: "\(track.name) — \(track.artistName)", url: MusicContentLink.track(snapshot)?.url)
    }
    static func playlist(_ playlist: LibraryPlaylistValue, tracks: [Track]) -> Self {
        let link = playlist.ownership == .account ? MusicContentLink(kind: .playlist, source: playlist.source.rawValue,
            identifier: playlist.providerID, title: playlist.name, subtitle: playlist.descriptionText) : nil
        let text = link == nil ? ([playlist.name] + tracks.enumerated().map { "\($0.offset + 1). \($0.element.name) — \($0.element.artistName)" }).joined(separator: "\n") : playlist.name
        return Self(title: playlist.name, text: text, url: link?.url)
    }
}

extension MusicContentLink {
    static func track(_ value: MusicTrackSnapshot) -> Self? {
        guard shareable(value.source, id: value.catalogID) else { return nil }
        return Self(kind: .track, source: value.source.rawValue, identifier: value.catalogID,
                    title: value.title, subtitle: value.artistName, playbackID: value.playbackID,
                    providerType: value.providerType, lyricID: value.lyricID ?? "",
                    albumID: value.albumSnapshot.flatMap { shareable($0.source, id: $0.providerID) ? $0.providerID : nil } ?? "",
                    albumTitle: value.album, artwork: publicArtwork(value.artworkReference))
    }
    static func lyrics(_ value: MusicTrackSnapshot, excerpt: String) -> Self? {
        guard LyricsShareText.isValid(excerpt), let track = track(value) else { return nil }
        return Self(kind: .lyrics, source: track.source, identifier: track.identifier, title: track.title,
                    subtitle: track.subtitle, playbackID: track.playbackID, providerType: track.providerType,
                    lyricID: track.lyricID, albumID: track.albumID, albumTitle: track.albumTitle,
                    artwork: track.artwork, excerpt: excerpt)
    }
    var sharedTrack: MusicTrackSnapshot? {
        guard kind == .track || kind == .lyrics, let source = CatalogSource(rawValue: source) else { return nil }
        let album = albumID.isEmpty ? nil : MusicAlbumSnapshot(source: source, providerID: albumID, title: albumTitle)
        return MusicTrackSnapshot(source: source, catalogID: identifier, playbackID: playbackID.isEmpty ? identifier : playbackID,
            providerType: providerType, title: title.isEmpty ? "分享的歌曲" : title,
            artists: subtitle.isEmpty ? [] : [subtitle], album: albumTitle, pictureID: artwork.isEmpty ? nil : artwork,
            lyricID: lyricID.isEmpty ? nil : lyricID, duration: 0, albumSnapshot: album)
    }
    static func album(_ value: MusicAlbumSnapshot) -> Self? {
        guard shareable(value.source, id: value.providerID) else { return nil }
        return Self(kind: .album, source: value.source.rawValue, identifier: value.providerID,
                    title: value.title, subtitle: value.artistNames.joined(separator: " / "), artwork: publicArtwork(value.artworkURL))
    }
    static func artist(_ value: MusicArtistSnapshot) -> Self? {
        guard shareable(value.source, id: value.providerID) else { return nil }
        return Self(kind: .artist, source: value.source.rawValue, identifier: value.providerID, title: value.name, artwork: publicArtwork(value.artworkURL))
    }
    private static func shareable(_ source: CatalogSource, id: String) -> Bool {
        source != .mock && !id.isEmpty && id.utf8.count <= 512 && !id.hasPrefix("display:") && !id.hasPrefix("search-track:")
    }
    private static func publicArtwork(_ value: String?) -> String {
        guard let value, let parts = URLComponents(string: value), parts.scheme == "https",
              parts.user == nil, parts.password == nil, value.utf8.count <= 2048 else { return "" }
        return value
    }
    var route: Route {
        let source = CatalogSource(rawValue: source)!
        switch kind {
        case .album:
            return .catalogAlbum(MusicAlbumSnapshot(source: source, providerID: identifier, title: title.isEmpty ? "专辑" : title, artworkURL: artwork.isEmpty ? nil : artwork))
        case .artist:
            return .catalogArtist(MusicArtistSnapshot(source: source, providerID: identifier, name: title.isEmpty ? "艺人" : title, artworkURL: artwork.isEmpty ? nil : artwork))
        case .playlist:
            return .searchPlaylist(MusicPlaylistSnapshot(source: source, externalID: identifier, title: title.isEmpty ? "播放列表" : title,
                subtitle: subtitle, artworkURL: artwork.isEmpty ? nil : artwork, trackCount: 0, ownerAccountID: "", isEditable: false))
        case .track, .lyrics:
            return .sharedTrack(sharedTrack!)
        }
    }
}

#if os(iOS)
import UIKit
import LinkPresentation
/// A URL is the shared object, so recipients can tap the card to open Miulu.
/// The rendered PNG supplies the native share preview; image-only export is separate.
private final class MusicCardActivityItemSource: NSObject, UIActivityItemSource {
    let item: MusicShareItem
    let image: UIImage
    init(item: MusicShareItem, image: UIImage) { self.item = item; self.image = image }
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { item.url! }
    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        if activityType == .copyToPasteboard { return item.url?.absoluteString }
        return item.url
    }
    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.originalURL = item.url; metadata.url = item.url
        metadata.title = "\(item.text)\n— \(item.title) · Miulu"
        metadata.imageProvider = NSItemProvider(object: image)
        return metadata
    }
}
struct MusicActivitySheet: UIViewControllerRepresentable {
    let item: MusicShareItem
    func makeUIViewController(context: Context) -> UIActivityViewController {
        var items: [Any]
        if let data = item.imageData, let image = UIImage(data: data) {
            if item.sharesImage || item.url == nil {
                items = [image]
                if let url = item.url { items.append(url) }
            } else {
                items = [MusicCardActivityItemSource(item: item, image: image)]
            }
        } else {
            items = [item.text]
            if let url = item.url { items.append(url) }
        }
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

extension View {
    func musicShareSheet(item: Binding<MusicShareItem?>) -> some View {
        sheet(item: item) { value in
#if os(iOS)
            MusicActivitySheet(item: value)
#else
            VStack(spacing: 20) {
                Text(value.title).font(.headline)
                if let data = value.imageData, value.sharesImage || value.url == nil {
                    ShareLink(item: MusicSharePNG(data: data), preview: SharePreview(value.title)) { Label("分享图片", systemImage: "square.and.arrow.up") }
                } else {
                    ShareLink(item: value.url?.absoluteString ?? value.text) { Label("分享", systemImage: "square.and.arrow.up") }
                }
                Button("完成") { item.wrappedValue = nil }
            }.padding(24).frame(minWidth: 280)
#endif
        }
    }
}

struct SharedTrackDetailView: View {
    let track: MusicTrackSnapshot
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var context
    var body: some View {
        List {
            VStack(spacing: 20) {
                ArtworkView(seed: track.id, url: track.artworkReference, targetSize: 280)
                    .frame(width: 260, height: 260)
                Text(track.title).font(.title2.bold())
                Text(track.artistName).foregroundStyle(.secondary)
                Button("播放", systemImage: "play.fill") { player.playCatalog(track, in: [track], context: context) }
                    .buttonStyle(.borderedProminent)
            }.frame(maxWidth: .infinity).padding(.vertical, 24).listRowSeparator(.hidden)
            RemoteTrackRow(result: track, playbackQueue: [track], recordsSearchHistory: false)
        }
        .listStyle(.plain)
        .navigationTitle("分享的歌曲")
        .catalogLibraryMetadata()
    }
}

struct MusicSharePNG: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
    }
}
