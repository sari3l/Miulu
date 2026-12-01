#if os(iOS)
import Observation
import SwiftData
import SwiftUI

@MainActor @Observable
final class PlaylistAddSession {
    let playlist: LibraryPlaylistValue
    private(set) var isSaving = false
    var errorMessage: String?
    @ObservationIgnored private var operation: Task<Void, Never>?

    init(playlist: LibraryPlaylistValue) { self.playlist = playlist }

    func contains(_ track: Track, in snapshot: LibraryReadSnapshot) -> Bool {
        guard let current = snapshot.playlistsByID[playlist.localID] else { return false }
        return LibraryCollectionStore.contains(track, in: current, snapshot: snapshot)
    }

    func toggle(_ tracks: [Track], using library: LibraryCollectionStore, context: ModelContext) {
        guard !isSaving else { return }
        isSaving = true
        operation = Task { @MainActor in
            defer { isSaving = false; operation = nil }
            do { try await library.toggle(tracks, in: playlist, context: context) }
            catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func cancel() { operation?.cancel() }
}

struct PlaylistAddTrackRow: View {
    let track: Track
    let session: PlaylistAddSession
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var context

    var body: some View {
        let added = session.contains(track, in: snapshot)
        let isAuditioning = player.audition.track?.sourceIdentity == track.sourceIdentity
        let playlist = snapshot.playlistsByID[session.playlist.localID] ?? session.playlist
        HStack(spacing: 12) {
            Button {
                player.toggleAudition(track) { message in
                    session.errorMessage = "无法试听：\(message)"
                }
            } label: {
                MusicPickerLabel(title: track.name, subtitle: track.artistNames.joined(separator: " / "),
                                 artwork: track.coverURL, seed: track.sourceIdentity,
                                 isAuditioning: isAuditioning, isAuditionLoading: player.audition.isLoading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(isAuditioning ? "取消试听" : "试听")\(track.name)")
            .accessibilityValue(isAuditioning ? (player.audition.isLoading ? "正在加载试听" : "正在试听") : "")
            PlaylistAddControl(
                isAdded: added,
                isDisabled: session.isSaving || (added ? !playlist.canRemoveEntries : !playlist.canAddTracks || !playlist.accepts(track)),
                label: added ? "取消添加\(track.name)" : "添加\(track.name)"
            ) {
                session.toggle([track], using: library, context: context)
            }
            .accessibilityValue(added ? "已添加" : "未添加")
            .accessibilityHint(session.playlist.accepts(track) ? "" : "此账号歌单只支持同一渠道的歌曲")
        }
        .padding(.vertical, 6)
    }
}

struct MusicPickerLabel: View {
    let title: String
    let subtitle: String
    let artwork: String?
    let seed: String
    var showsDisclosure = false
    var isAuditioning = false
    var isAuditionLoading = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(seed: seed, url: artwork, cornerRadius: 6, targetSize: 52)
                .frame(width: 52, height: 52)
                .overlay {
                    if isAuditioning {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.4))
                        if isAuditionLoading { ProgressView().tint(.white) }
                        else { Image(systemName: "pause.fill").font(.system(size: 18)).foregroundStyle(.white) }
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(MusicDisplayText.simplified(title)).foregroundStyle(.primary).lineLimit(1)
                Text(MusicDisplayText.simplified(subtitle)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
    }
}

struct PlaylistAddAllButton: View {
    let tracks: [Track]
    let session: PlaylistAddSession
    @LibraryRead private var snapshot: LibraryReadSnapshot
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context

    var body: some View {
        let playlist = snapshot.playlistsByID[session.playlist.localID] ?? session.playlist
        let remaining = tracks.filter { !session.contains($0, in: snapshot) }
        let completed = remaining.isEmpty && !tracks.isEmpty
        let addable = remaining.filter { playlist.accepts($0) }
        PlaylistAddControl(
            isAdded: completed,
            isDisabled: session.isSaving || (completed ? !playlist.canRemoveEntries : !playlist.canAddTracks || addable.isEmpty),
            label: completed ? "取消全部添加" : "全部添加"
        ) {
            session.toggle(completed ? tracks : tracks.filter { playlist.accepts($0) }, using: library, context: context)
        }
        .accessibilityValue(completed ? "已全部添加" : remaining.count == tracks.count ? "未添加" : "已添加部分歌曲")
        .accessibilityIdentifier("playlist-add-all")
    }
}

/// Selection is reversible, with matching trailing controls for songs and collections.
private struct PlaylistAddControl: View {
    let isAdded: Bool
    let isDisabled: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isAdded ? "checkmark" : "plus.circle")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .font(.system(size: 18, weight: .regular))
        .foregroundStyle(.tint)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isAdded ? .isSelected : [])
    }
}
#endif
