import SwiftUI
import SwiftData

struct RecentlyAddedView: View {
    @Query(
        filter: #Predicate<Track> { $0.isInLibrary == true },
        sort: \Track.addedAt,
        order: .reverse
    )
    private var tracks: [Track]
    @Environment(PlayerController.self) private var player
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(groupedTracks) { group in
                    VStack(alignment: .leading, spacing: 16) {
                        Text(group.period.title)
                            .font(.title2.weight(.bold))

                        ResponsiveMediaGrid(items: group.tracks) { track in
                            Button {
                                player.play(track, in: sortedTracks, context: modelContext)
                            } label: {
                                MediaCard(
                                    title: track.name,
                                    subtitle: albumName(for: track),
                                    seed: track.sourceIdentity,
                                    url: track.coverURL
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(track.name)，专辑\(albumName(for: track))")
                            .accessibilityHint("播放歌曲")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView(
                    "没有最近添加的歌曲",
                    systemImage: "music.note",
                    description: Text("添加到资料库的歌曲会显示在这里。")
                )
            }
        }
        .navigationTitle("最近添加")
    }

    private var sortedTracks: [Track] {
        tracks.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt {
                return lhs.addedAt > rhs.addedAt
            }

            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }

            return lhs.localID.uuidString < rhs.localID.uuidString
        }
    }

    private var groupedTracks: [RecentlyAddedTrackGroup] {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date.now
        let currentYear = calendar.component(.year, from: now)
        var groups: [RecentlyAddedPeriod: [Track]] = [:]
        var orderedPeriods: [RecentlyAddedPeriod] = []

        for track in sortedTracks {
            let period = RecentlyAddedPeriod(
                date: track.addedAt,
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
