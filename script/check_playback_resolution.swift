import Foundation

nonisolated enum PlaybackRoute: Equatable, Sendable { case official, unlock }
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
nonisolated struct CatalogLyricsRequest {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
}

@main struct PlaybackResolutionProbe {
    static func song(_ source: CatalogSource, _ id: String, title: String = "夜曲", artist: String = "周杰伦", duration: Double = 226) -> MusicTrackSnapshot {
        MusicTrackSnapshot(source: source, catalogID: id, playbackID: "play-\(id)", providerType: source == .qq ? 7 : nil,
                           title: title, artists: [artist], album: "十一月的萧邦", pictureID: nil, lyricID: nil, duration: duration)
    }

    static func attempt(_ plan: inout PlaybackResolutionPlan, source: CatalogSource, route: PlaybackRoute, id: String) {
        guard case .attempt(let value) = plan.next() else { preconditionFailure("Expected an endpoint") }
        precondition(value.request.source == source && value.query.source == source && value.route == route)
        precondition(value.request.playbackID == id && value.query.playbackID == id, "Each request must use its own provider ID")
    }

    static func main() {
        let qq = song(.qq, "qq")
        let netease = song(.netease, "netease", artist: "周杰倫")
        let joox = song(.joox, "joox", duration: 0)
        let recording = UnifiedCatalogIdentity.tracks([qq, netease, joox])[0]
        var known = PlaybackResolutionPlan(recording: recording, officialSources: [.netease, .qq])
        attempt(&known, source: .qq, route: .official, id: qq.playbackID)
        // A failed AVPlayer item resumes this same consumed plan. It must still
        // have the other official endpoint before any unlock endpoint.
        precondition(known.hasRemainingSteps && !known.didAttemptUnlock)
        attempt(&known, source: .netease, route: .official, id: netease.playbackID)
        attempt(&known, source: .qq, route: .unlock, id: qq.playbackID)
        attempt(&known, source: .netease, route: .unlock, id: netease.playbackID)
        guard case .attempt(let unknownDuration) = known.next() else { preconditionFailure() }
        precondition(unknownDuration.request.source == .joox && unknownDuration.query.duration == 226)
        precondition(known.didAttemptUnlock && !known.hasRemainingSteps && known.next() == nil)

        var single = PlaybackResolutionPlan(recording: qq, officialSources: [.netease, .qq])
        guard case .attempt(let anonymousQQ) = single.next() else { preconditionFailure() }
        precondition(anonymousQQ.request.source == .qq && anonymousQQ.request.providerType == 7,
                     "No account input can exclude the original QQ endpoint")
        guard case .discover(let sources) = single.next() else { preconditionFailure("Search missing official IDs before unlock") }
        precondition(sources == [.netease])
        single.includeDiscovered([song(.netease, "cover", artist: "其他歌手"), song(.netease, "live", title: "夜曲 (Live)"),
                                  song(.netease, "different", duration: 250), netease, netease])
        attempt(&single, source: .netease, route: .official, id: netease.playbackID)
        attempt(&single, source: .qq, route: .unlock, id: qq.playbackID)
        attempt(&single, source: .netease, route: .unlock, id: netease.playbackID)
        precondition(single.next() == nil, "Every endpoint/route can only be attempted once")

        var failedSearch = PlaybackResolutionPlan(recording: qq, officialSources: [.netease, .qq])
        _ = failedSearch.next()
        _ = failedSearch.next()
        failedSearch.includeDiscovered([])
        attempt(&failedSearch, source: .qq, route: .unlock, id: qq.playbackID)
        precondition(failedSearch.next() == nil, "Search failure cannot block unlock")

        var jooxOnly = PlaybackResolutionPlan(recording: joox, officialSources: [.netease, .qq])
        guard case .discover(let jooxSources) = jooxOnly.next() else { preconditionFailure() }
        precondition(jooxSources == [.netease, .qq])
        jooxOnly.includeDiscovered([netease])
        attempt(&jooxOnly, source: .netease, route: .official, id: netease.playbackID)
        attempt(&jooxOnly, source: .joox, route: .unlock, id: joox.playbackID)

        let localURL = URL(fileURLWithPath: "/tmp/local-audio.m4a")
        var local = PlaybackResolutionPlan(recording: song(.mock, "local"), officialSources: [.netease, .qq], cachedURL: localURL)
        guard case .attempt(let localAttempt) = local.next() else { preconditionFailure() }
        precondition(localAttempt.cachedURL == localURL && local.next() == nil, "Local files never trigger remote discovery")
        print("PASS: official sources before unlock, anonymous eligibility, missing-source discovery, strict recording match, provider IDs/type/duration, runtime continuation and finite exhaustion")
    }
}
