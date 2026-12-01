import Foundation
import Observation

nonisolated struct HomeEditorialSlot: Identifiable, Sendable {
    let theme: MusicDiscoveryTheme?
    var id: String { theme?.rawValue ?? "daily-picks" }
    var title: String { theme?.title ?? "今日精选" }
    var subtitle: String { theme?.subtitle ?? "换张歌单，发现新的喜欢" }
    var isFeatured: Bool { theme == nil }
}

nonisolated struct HomeEditorialPlan: Sendable {
    let daySeed: Int
    let slots: [HomeEditorialSlot]

    init(date: Date = .now, calendar: Calendar = .current) {
        daySeed = Int(calendar.startOfDay(for: date).timeIntervalSince1970 / 86_400)
        let hour = calendar.component(.hour, from: date)
        let scene: MusicDiscoveryTheme = switch hour {
        case 6..<12: .focus
        case 12..<23: .relax
        default: .night
        }
        let rotating: [MusicDiscoveryTheme] = [.pop, .electronic, .rock, .jazz, .classical]
        let index = ((daySeed % rotating.count) + rotating.count) % rotating.count
        slots = [HomeEditorialSlot(theme: nil), HomeEditorialSlot(theme: scene),
                 HomeEditorialSlot(theme: .mandarin), HomeEditorialSlot(theme: rotating[index]),
                 HomeEditorialSlot(theme: rotating[(index + 1) % rotating.count])]
    }
}

struct HomeEditorialSection: Identifiable {
    let slot: HomeEditorialSlot
    var playlists: [MusicPlaylistSnapshot] = []
    var isLoading = true
    var unavailable = false
    var id: String { slot.id }
}

/// Stable daily ordering within each source, with source priority and deduplication.
nonisolated enum HomeEditorialComposer {
    static func select(
        groups: [[MusicPlaylistSnapshot]], excluding: [MusicPlaylistSnapshot],
        daySeed: Int, limit: Int
    ) -> [MusicPlaylistSnapshot] {
        guard limit > 0 else { return [] }
        var ids = Set(excluding.map(\.id))
        var titles = Set(excluding.map { titleKey($0.title) }.filter { !$0.isEmpty })
        let ordered = groups.flatMap { $0 }.sorted {
            let lhsSource = CatalogSourcePriority.weight($0.source)
            let rhsSource = CatalogSourcePriority.weight($1.source)
            if lhsSource != rhsSource { return lhsSource > rhsSource }
            let lhs = rank($0.id, seed: daySeed)
            let rhs = rank($1.id, seed: daySeed)
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        var result: [MusicPlaylistSnapshot] = []
        for item in ordered {
            let title = titleKey(item.title)
            guard !ids.contains(item.id), title.isEmpty || !titles.contains(title) else { continue }
            ids.insert(item.id)
            if !title.isEmpty { titles.insert(title) }
            result.append(item)
            if result.count == limit { return result }
        }
        return result
    }

    private static func titleKey(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func rank(_ id: String, seed: Int) -> UInt64 {
        "\(seed):\(id)".utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
    }
}

@Observable @MainActor
final class HomeEditorialContent {
    private(set) var plan = HomeEditorialPlan()
    private(set) var sections: [HomeEditorialSection] = []
    private(set) var isLoading = false
    private(set) var loadedAt: Date?
    @ObservationIgnored private var loadedSources: [CatalogSource] = []
    @ObservationIgnored private var loadingSources: [CatalogSource] = []
    @ObservationIgnored private var loadID: UUID?

    init() { sections = plan.slots.map { HomeEditorialSection(slot: $0) } }

    var isUnavailable: Bool { loadedAt != nil && !isLoading && sections.allSatisfy { $0.playlists.isEmpty } }

    func load(using discovery: MusicDiscoveryStore, forceRefresh: Bool = false) async {
        let sources = discovery.sources
        guard !isLoading || loadingSources != sources else { return }
        if !forceRefresh, loadedSources == sources, let loadedAt, Date.now.timeIntervalSince(loadedAt) < 15 * 60 { return }
        let id = UUID()
        loadID = id
        loadingSources = sources
        if loadedSources != sources {
            sections = plan.slots.map { HomeEditorialSection(slot: $0) }
            loadedAt = nil
        }
        isLoading = true
        defer { if loadID == id { isLoading = false; loadID = nil } }
        // Keep the active page stable across clock changes and playback updates.
        // Only explicit refresh adopts a new day's themes.
        if forceRefresh { plan = HomeEditorialPlan() }
        var updated: [HomeEditorialSection] = []
        for slot in plan.slots {
            let requests = sources.map { MusicDiscoveryRequest(source: $0, kind: .playlists, theme: slot.theme) }
            await withTaskGroup(of: Void.self) { group in
                for request in requests {
                    group.addTask { await discovery.load(request, forceRefresh: forceRefresh) }
                }
            }
            guard !Task.isCancelled, loadID == id, discovery.sources == sources else { return }
            let playlists = HomeEditorialComposer.select(
                groups: requests.map { discovery.state(for: $0).feed.playlists },
                excluding: updated.flatMap(\.playlists), daySeed: plan.daySeed,
                limit: slot.isFeatured ? 4 : 8
            )
            updated.append(HomeEditorialSection(slot: slot, playlists: playlists, isLoading: false, unavailable: playlists.isEmpty))
            // Populate first launch progressively. Refresh replaces one complete
            // snapshot, so a late response cannot shuffle cards under the finger.
            if loadedAt == nil {
                sections = updated + plan.slots.dropFirst(updated.count).map { HomeEditorialSection(slot: $0) }
            }
        }
        sections = updated
        loadedAt = .now
        loadedSources = sources
    }
}
