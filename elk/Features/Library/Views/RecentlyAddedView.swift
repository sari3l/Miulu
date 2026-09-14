import SwiftUI
import SwiftData

struct RecentlyAddedView: View {
    @Query private var entries: [PlaylistEntry]
    @Environment(LibraryCollectionStore.self) private var collectionStore
    @Environment(\.modelContext) private var context
    @State private var searchText = ""
    var body: some View {
        let library = collectionStore.snapshotCache.snapshot(entries: entries, context: context)
        let sortedTracks = library.recentlyAddedTracks.filter { libraryTrackMatches($0, query: searchText) }
        let groups = groupedTracks(sortedTracks, addedDates: library.addedDates)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 16) {
                        Text(group.period.title)
                            .font(.title2.weight(.bold))

                        ResponsiveMediaGrid(items: group.tracks) { track in
                            LibraryPlayableTrackCard(
                                track: track,
                                subtitle: albumName(for: track),
                                playbackQueue: sortedTracks,
                                playbackQueueTitle: "最近添加"
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if sortedTracks.isEmpty {
                ContentUnavailableView(
                    "没有最近添加的歌曲",
                    systemImage: "music.note",
                    description: Text("添加到资料库的歌曲会显示在这里。")
                )
            }
        }
        .navigationTitle("最近添加")
        .librarySearch($searchText, prompt: "在最近添加中查找")
        .loadLibraryPlaylists()
    }

    private func groupedTracks(_ tracks: [Track], addedDates: [String: Date]) -> [RecentlyAddedTrackGroup] {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date.now
        let currentYear = calendar.component(.year, from: now)
        var groups: [RecentlyAddedPeriod: [Track]] = [:]
        var orderedPeriods: [RecentlyAddedPeriod] = []

        for track in tracks {
            let period = RecentlyAddedPeriod(
                date: addedDates[track.libraryIdentity] ?? track.addedAt,
                now: now,
                currentYear: currentYear,
                calendar: calendar
            )

            if groups[period] == nil {
                orderedPeriods.append(period)
            }
            groups[period, default: []].append(track)
        }

        return orderedPeriods.compactMap { period in
            guard let tracks = groups[period] else { return nil }
            return RecentlyAddedTrackGroup(period: period, tracks: tracks)
        }
    }

    private func albumName(for track: Track) -> String {
        let name = track.albumName.isEmpty ? track.album?.name ?? "" : track.albumName
        return name.isEmpty ? "未知专辑" : name
    }

}

private struct RecentlyAddedTrackGroup: Identifiable {
    let period: RecentlyAddedPeriod
    let tracks: [Track]

    var id: RecentlyAddedPeriod { period }
}

private enum RecentlyAddedPeriod: Hashable {
    case today
    case currentYear(Int)
    case year(Int)

    init(date: Date, now: Date, currentYear: Int, calendar: Calendar) {
        if calendar.isDate(date, inSameDayAs: now) {
            self = .today
            return
        }

        let year = calendar.component(.year, from: date)
        self = year == currentYear ? .currentYear(year) : .year(year)
    }

    var title: String {
        switch self {
        case .today:
            "今天"
        case .currentYear:
            "今年"
        case let .year(year):
            String(year)
        }
    }
}
