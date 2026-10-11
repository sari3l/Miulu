import Foundation
import Synchronization

nonisolated enum PlaybackRoute: Equatable, Sendable { case official, unlock }
nonisolated struct PyncmdArtworkRequest {
    init?(source: CatalogSource, id: String, size: Int) { nil }
    var reference: String { "" }
}
nonisolated struct CatalogLyricsRequest {
    let source: CatalogSource
    let lyricID: String?
    let playbackID: String
    let title = ""
    let artists: [String] = []
    let album = ""
    let duration: TimeInterval = 0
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

    static func main() async throws {
        let qq = song(.qq, "qq")
        let netease = song(.netease, "netease", artist: "周杰倫")
        let joox = song(.joox, "joox", duration: 0)
        var channels = PlaybackResolutionPlan(recording: qq, officialSources: [], unlockChannels: [.pyncmd, .youtube])
        channels.includeDiscovered([netease, joox])
        var youtubeCount = 0
        var sawYouTube = false
        while let step = channels.next() {
            guard case .attempt(let value) = step else { preconditionFailure() }
            if value.unlockChannel == .youtube {
                youtubeCount += 1
                sawYouTube = true
            } else { precondition(!sawYouTube, "YouTube remains the final experimental fallback") }
        }
        precondition(youtubeCount == 1, "YouTube searches once per recording, not once per catalog ID")
        var noUnlock = PlaybackResolutionPlan(recording: qq, officialSources: [.qq], unlockChannels: [])
        attempt(&noUnlock, source: .qq, route: .official, id: qq.playbackID)
        precondition(noUnlock.next() == nil && !noUnlock.didAttemptUnlock, "Disabled channels must not enter the plan")
        var youtubeOnly = PlaybackResolutionPlan(recording: qq, officialSources: [], unlockChannels: [.youtube])
        guard case .attempt(let youtubeAttempt) = youtubeOnly.next() else { preconditionFailure() }
        precondition(youtubeAttempt.unlockChannel == .youtube && youtubeOnly.next() == nil)
        // Search has no deliberate source: stored primary and mapping order
        // must not decide priority.
        var recording = netease
        recording.alternateProviders = joox.providerReferences + qq.providerReferences
        var known = PlaybackResolutionPlan(recording: recording, officialSources: [.netease, .qq])
        attempt(&known, source: .qq, route: .official, id: qq.playbackID)
        // A failed AVPlayer item resumes this same consumed plan. It must still
        // have the other official endpoint before any unlock endpoint.
        precondition(known.hasRemainingSteps && !known.didAttemptUnlock)
        attempt(&known, source: .netease, route: .official, id: netease.playbackID)
        attempt(&known, source: .netease, route: .unlock, id: netease.playbackID)
        guard case .attempt(let unknownDuration) = known.next() else { preconditionFailure() }
        precondition(unknownDuration.request.source == .joox && unknownDuration.query.duration == 226)
        precondition(known.didAttemptUnlock && !known.hasRemainingSteps && known.next() == nil)

        var explicit = PlaybackResolutionPlan(recording: recording, officialSources: [.qq, .netease], preferredSource: .netease)
        attempt(&explicit, source: .netease, route: .official, id: netease.playbackID)
        attempt(&explicit, source: .qq, route: .official, id: qq.playbackID)
        attempt(&explicit, source: .netease, route: .unlock, id: netease.playbackID)
        attempt(&explicit, source: .joox, route: .unlock, id: joox.playbackID)
        precondition(explicit.next() == nil)
        var following = PlaybackResolutionPlan(recording: recording, officialSources: [.netease, .qq])
        attempt(&following, source: .qq, route: .official, id: qq.playbackID)

        // Collection intent must be captured before deduplication replaces the
        // visible primary provider with the highest-weight provider.
        let albumID = CatalogEntityID(source: .netease, kind: .album, providerID: "album")
        let albumContext = PlaybackSourceContext.catalog(albumID: albumID, playlistID: nil, trackSource: netease.source)
        let playlistContext = PlaybackSourceContext.catalog(albumID: nil, playlistID: "netease:playlist:list", trackSource: netease.source)
        let searchContext = PlaybackSourceContext.catalog(albumID: nil, playlistID: nil, trackSource: netease.source)
        let merged = UnifiedCatalogIdentity.tracks([netease, qq, joox])[0]
        precondition(merged.source == .qq)
        let mergedPlaylistContext = PlaybackSourceContext.catalog(albumID: nil, playlistID: "netease:playlist:list", trackSource: merged.source)
        precondition(mergedPlaylistContext.preferredSource(for: merged.source) == .netease,
                     "The playlist identity wins even if its row was merged before playback")
        for context in [albumContext, playlistContext] {
            var collection = PlaybackResolutionPlan(recording: merged, officialSources: [.qq, .netease],
                preferredSource: context.preferredSource(for: merged.source))
            attempt(&collection, source: .netease, route: .official, id: netease.playbackID)
            // URL and runtime failures consume the same remaining plan.
            attempt(&collection, source: .qq, route: .official, id: qq.playbackID)
            attempt(&collection, source: .netease, route: .unlock, id: netease.playbackID)
            attempt(&collection, source: .joox, route: .unlock, id: joox.playbackID)
            precondition(collection.next() == nil)
        }
        precondition(searchContext.preferredSource(for: netease.source) == nil,
                     "A clicked search result is still automatically ranked")
        let mixedPlaylist = PlaybackSourceContext.collection(.mock)
        precondition(mixedPlaylist.preferredSource(for: .netease) == .netease
                     && mixedPlaylist.preferredSource(for: .qq) == .qq
                     && mixedPlaylist.preferredSource(for: .mock) == nil,
                     "Local mixed playlists retain each entry's source; local files do not gain a remote source")
        var weightedRemainder = PlaybackResolutionPlan(recording: merged, officialSources: [.netease, .joox, .qq], preferredSource: .joox)
        attempt(&weightedRemainder, source: .joox, route: .official, id: joox.playbackID)
        attempt(&weightedRemainder, source: .qq, route: .official, id: qq.playbackID)
        attempt(&weightedRemainder, source: .netease, route: .official, id: netease.playbackID)
        var fallbackOnlyOriginal = PlaybackResolutionPlan(recording: merged, officialSources: [.qq, .netease], preferredSource: .joox)
        attempt(&fallbackOnlyOriginal, source: .joox, route: .unlock, id: joox.playbackID)
        attempt(&fallbackOnlyOriginal, source: .qq, route: .official, id: qq.playbackID)
        attempt(&fallbackOnlyOriginal, source: .netease, route: .official, id: netease.playbackID)
        attempt(&fallbackOnlyOriginal, source: .netease, route: .unlock, id: netease.playbackID)
        precondition(fallbackOnlyOriginal.next() == nil, "A fallback-only collection source is attempted once before other providers")

        var missingOriginal = PlaybackResolutionPlan(recording: qq, officialSources: [.qq, .netease], preferredSource: .netease)
        guard case .discover(.netease) = missingOriginal.next() else {
            preconditionFailure("Discover a known collection source before falling back to stored mappings")
        }
        missingOriginal.includeDiscovered([netease])
        attempt(&missingOriginal, source: .netease, route: .official, id: netease.playbackID)
        attempt(&missingOriginal, source: .qq, route: .official, id: qq.playbackID)
        var unavailableOriginal = PlaybackResolutionPlan(recording: qq, officialSources: [.qq, .netease], preferredSource: .netease)
        _ = unavailableOriginal.next()
        unavailableOriginal.includeDiscovered([])
        attempt(&unavailableOriginal, source: .qq, route: .official, id: qq.playbackID)
        attempt(&unavailableOriginal, source: .qq, route: .unlock, id: qq.playbackID)
        precondition(unavailableOriginal.next() == nil, "A missing original source must not loop or block fallback")
        var disabledOriginal = PlaybackResolutionPlan(recording: merged, officialSources: [.qq, .netease],
            preferredSource: .netease, availableSources: [.qq])
        attempt(&disabledOriginal, source: .qq, route: .official, id: qq.playbackID)
        precondition(disabledOriginal.next() == nil, "An explicit collection cannot enable a disabled source")

        var single = PlaybackResolutionPlan(recording: qq, officialSources: [.netease, .qq])
        guard case .attempt(let anonymousQQ) = single.next() else { preconditionFailure() }
        precondition(anonymousQQ.request.source == .qq && anonymousQQ.request.providerType == 7,
                     "No account input can exclude the original QQ endpoint")
        guard case .discover(let source) = single.next() else { preconditionFailure("Search missing official IDs before unlock") }
        precondition(source == .netease)
        single.includeDiscovered([song(.netease, "cover", artist: "其他歌手"), song(.netease, "live", title: "夜曲 (Live)"),
                                  song(.netease, "different", duration: 250), netease, netease])
        attempt(&single, source: .netease, route: .official, id: netease.playbackID)
        attempt(&single, source: .netease, route: .unlock, id: netease.playbackID)
        attempt(&single, source: .qq, route: .unlock, id: qq.playbackID)
        precondition(single.next() == nil, "Every endpoint/route can only be attempted once")

        var failedSearch = PlaybackResolutionPlan(recording: qq, officialSources: [.netease, .qq])
        _ = failedSearch.next()
        _ = failedSearch.next()
        failedSearch.includeDiscovered([])
        attempt(&failedSearch, source: .qq, route: .unlock, id: qq.playbackID)
        precondition(failedSearch.next() == nil, "Search failure cannot block unlock")

        var jooxOnly = PlaybackResolutionPlan(recording: joox, officialSources: [.netease, .qq])
        guard case .discover(let firstSource) = jooxOnly.next() else { preconditionFailure() }
        precondition(firstSource == .qq, "Discover the highest-priority source first")
        jooxOnly.includeDiscovered([qq])
        attempt(&jooxOnly, source: .qq, route: .official, id: qq.playbackID)
        // A successful QQ attempt stops here without requesting NetEase. Only
        // playback failure advances the plan to its remaining source.
        guard case .discover(let secondSource) = jooxOnly.next() else { preconditionFailure() }
        precondition(secondSource == .netease)
        jooxOnly.includeDiscovered([netease])
        attempt(&jooxOnly, source: .netease, route: .official, id: netease.playbackID)
        attempt(&jooxOnly, source: .netease, route: .unlock, id: netease.playbackID)
        attempt(&jooxOnly, source: .joox, route: .unlock, id: joox.playbackID)
        precondition(jooxOnly.next() == nil)

        var sparse = PlaybackResolutionPlan(recording: netease, officialSources: [.qq, .netease])
        attempt(&sparse, source: .netease, route: .official, id: netease.playbackID)
        precondition(!sparse.didAttemptUnlock, "A missing higher-priority mapping must not delay a known endpoint")

        var duplicateSources = PlaybackResolutionPlan(recording: joox, officialSources: [.netease, .qq, .qq])
        for expected in [CatalogSource.qq, .netease] {
            guard case .discover(let source) = duplicateSources.next() else { preconditionFailure() }
            precondition(source == expected)
            duplicateSources.includeDiscovered([])
        }
        attempt(&duplicateSources, source: .joox, route: .unlock, id: joox.playbackID)
        precondition(duplicateSources.next() == nil)

        var disabled = PlaybackResolutionPlan(recording: recording, officialSources: [.qq, .netease], availableSources: [.netease])
        attempt(&disabled, source: .netease, route: .official, id: netease.playbackID)
        attempt(&disabled, source: .netease, route: .unlock, id: netease.playbackID)
        precondition(disabled.next() == nil, "Disabled mappings are retained but never attempted or discovered")
        var unmapped = recording
        unmapped.hasPrimaryProvider = false
        unmapped.alternateProviders = nil
        var sourceLess = PlaybackResolutionPlan(recording: unmapped, officialSources: [.netease, .qq])
        guard case .discover(.qq) = sourceLess.next() else { preconditionFailure("A source-less entity resolves lazily") }

        let localURL = URL(fileURLWithPath: "/tmp/local-audio.m4a")
        var local = PlaybackResolutionPlan(recording: song(.mock, "local"), officialSources: [.netease, .qq], cachedURL: localURL)
        guard case .attempt(let localAttempt) = local.next() else { preconditionFailure() }
        precondition(localAttempt.cachedURL == localURL && local.next() == nil, "Local files never trigger remote discovery")
        checkMetadataFallback(qq: qq, netease: netease, joox: joox)
        try await checkProviderTransport(qq: qq)
        print("PASS: collection source before weighted fallback, search weights, merged provenance, missing/disabled original sources, sparse mappings, sequential discovery, official sources before unlock, anonymous eligibility, strict recording match, provider IDs/type/duration, runtime continuation and finite exhaustion")
    }

    static func checkMetadataFallback(qq: MusicTrackSnapshot, netease: MusicTrackSnapshot, joox: MusicTrackSnapshot) {
        var discovered = PlaybackResolutionPlan(recording: qq, officialSources: [.qq])
        attempt(&discovered, source: .qq, route: .official, id: qq.playbackID)
        discovered.includeDiscovered([joox])
        attempt(&discovered, source: .joox, route: .unlock, id: joox.playbackID)
        precondition(discovered.next() == nil, "A discovered native Joox mapping must remove the pending QQ metadata search")

        var duplicateQQ = qq
        duplicateQQ.alternateProviders = song(.qq, "alternate-qq").providerReferences + netease.providerReferences
        var missing = PlaybackResolutionPlan(recording: duplicateQQ, officialSources: [])
        attempt(&missing, source: .netease, route: .unlock, id: netease.playbackID)
        attempt(&missing, source: .qq, route: .unlock, id: qq.playbackID)
        missing.includeDiscovered([song(.qq, "late-qq")])
        precondition(missing.next() == nil && !missing.hasRemainingSteps,
                     "Missing Joox mappings permit only one metadata lookup after known IDs, even with multiple QQ mappings")

        var disabledJoox = PlaybackResolutionPlan(recording: duplicateQQ, officialSources: [], availableSources: [.qq, .netease])
        attempt(&disabledJoox, source: .netease, route: .unlock, id: netease.playbackID)
        precondition(disabledJoox.next() == nil, "QQ metadata fallback must not silently re-enable a disabled Joox source")
    }

    static func checkProviderTransport(qq: MusicTrackSnapshot) async throws {
        let jooxID = "native+joox/id==&x%2B"
        let nativeJoox = MusicTrackSnapshot(source: .joox, catalogID: "joox-catalog-id", playbackID: jooxID,
            title: "夜曲", artists: ["周杰倫"], album: "十一月的蕭邦", pictureID: nil, lyricID: nil, duration: 0)
        let merged = UnifiedCatalogIdentity.tracks([qq, nativeJoox])[0]
        precondition(merged.source == .qq && merged.providerReferences.count == 2)
        let restored = try JSONDecoder().decode(MusicTrackSnapshot.self, from: JSONEncoder().encode(merged))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PyncmdClient(session: session)

        for response in [#"{"url":"https://audio.example/nocturne.mp3","br":320,"size":9000000}"#,
                         #"{"url":"","br":-1,"size":0}"#,
                         #"{"detail":"Upstream track unavailable"}"#] {
            ProviderProtocol.install(id: jooxID, response: response)
            var plan = PlaybackResolutionPlan(recording: restored, officialSources: [.qq], availableSources: [.qq, .joox])
            // Consuming a failed QQ official/VIP attempt must use the saved Joox
            // endpoint next, without any pyncmd search or unified/catalog ID.
            attempt(&plan, source: .qq, route: .official, id: qq.playbackID)
            guard case .attempt(let fallback) = plan.next() else { preconditionFailure() }
            precondition(fallback.query.source == .joox && fallback.query.playbackID == jooxID)
            do {
                let result = try await UnblockService.resolve(fallback.query, bitrate: 320, client: client)
                precondition(result.bitrate == 320 && response.contains("https://"))
            } catch UnblockService.ResolutionError.sourceFailed(let source, let reason) {
                precondition(source == .joox && !response.contains("https://"), "A valid stream must resolve successfully")
                precondition(reason == (response.contains("detail")
                    ? "Upstream track unavailable" : PyncmdError.streamUnavailable.localizedDescription))
            }
            precondition(ProviderProtocol.requestCount == 1 && plan.next() == nil && !plan.hasRemainingSteps,
                         "Known Joox playback must neither re-search nor repeat the same endpoint after failure")
        }
        print("PASS: merged QQ metadata → native Joox source/ID on the wire; empty URL and upstream errors preserved; no duplicate search")
    }
}

private final class ProviderProtocol: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var id = ""
        var response = ""
        var requestCount = 0
    }
    private static let state = Mutex(State())
    static var requestCount: Int { state.withLock { $0.requestCount } }
    static func install(id: String, response: String) {
        state.withLock { $0 = State(id: id, response: response) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        let body = Self.state.withLock { state in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.percentEncodedQuery!
            let decoded = URLComponents(string: "https://fixture/?" + query.replacingOccurrences(of: "+", with: "%20"))!
            let params = Dictionary(uniqueKeysWithValues: decoded.queryItems!.map { ($0.name, $0.value ?? "") })
            precondition(params["types"] == "url" && params["source"] == "joox" && params["id"] == state.id)
            precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
            state.requestCount += 1
            return state.response
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
