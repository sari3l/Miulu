import Foundation
import SwiftData

/// History keeps one row per recording, while retaining the number of listens
/// independently of the provider used for the most recent play.
nonisolated enum RecentPlaybackHistory {
    static let limit = 200

    static func record(_ track: Track, in playlist: Playlist, context: ModelContext, playedAt: Date) {
        // Migrate old counters before this listen changes the track's lifetime count.
        if playlist.entries.contains(where: { $0.recentPlayCount == 0 }) {
            normalize(playlist, in: context)
        }
        let entry = PlaylistEntry(position: 0, addedAt: playedAt, lastPlayedAt: playedAt,
                                  playlist: playlist, track: track)
        entry.recentPlayCount = 1
        context.insert(entry)
        if let record = track.identityRecord {
            record.playCount += 1
            if track.modelContext != nil {
                track.playCount += 1
                track.migratedPlayCount = track.playCount
            }
        } else { track.playCount += 1 }
        normalize(playlist, prioritizing: entry, in: context)
    }

    static func normalize(_ playlist: Playlist, prioritizing priority: PlaylistEntry? = nil,
                          in context: ModelContext) {
        let ordered = playlist.entries.sorted {
            if $0 === priority { return $1 !== priority }
            if $1 === priority { return false }
            let left = $0.lastPlayedAt ?? $0.addedAt
            let right = $1.lastPlayedAt ?? $1.addedAt
            if left != right { return left > right }
            if $0.position != $1.position { return $0.position < $1.position }
            return $0.localID.uuidString < $1.localID.uuidString
        }
        // Migrated history already has durable recording identity and its own
        // listen counter. Startup and widget reads need neither a temporary
        // Track/Album/Artist graph nor another cross-provider identity merge.
        if normalizeCanonical(ordered, in: playlist, context: context) { return }
        // Resolving a saved entry constructs a SwiftData presentation graph.
        // Reuse it through this normalization instead of rebuilding it for each
        // identity, grouping and legacy-counter pass.
        let resolved = Dictionary(uniqueKeysWithValues: ordered.compactMap { entry in
            entry.resolvedTrack.map { (entry.localID, $0) }
        })
        let snapshots = ordered.compactMap { resolved[$0.localID].map(snapshot) }
        var knownIdentities: [String: String] = [:]
        for entry in ordered {
            guard let track = resolved[entry.localID], let record = track.identityRecord else { continue }
            let key = "\(track.sourceRaw):track:\(track.playbackID)"
            if knownIdentities[key] == nil { knownIdentities[key] = record.localID.uuidString }
        }
        let recordings = UnifiedCatalogIdentity.tracks(snapshots, knownIdentities: knownIdentities)
        var recordingIDs: [String: String] = [:]
        for recording in recordings {
            for reference in recording.providerReferences {
                recordingIDs[reference.searchID] = recording.id
            }
        }

        var groups: [String: [PlaylistEntry]] = [:]
        var keys: [String] = []
        for entry in ordered {
            guard let track = resolved[entry.localID],
                  let key = track.identityRecord?.localID.uuidString ?? recordingIDs["\(track.sourceRaw):track:\(track.playbackID)"] else {
                remove(entry, from: playlist, in: context)
                continue
            }
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(entry)
        }
        for (position, key) in keys.enumerated() {
            guard let entries = groups[key], let newest = entries.first else { continue }
            if position < limit {
                let count = listenCount(entries, resolved: resolved)
                if newest.recentPlayCount != count { newest.recentPlayCount = count }
                if newest.position != position { newest.position = position }
                for duplicate in entries.dropFirst() { remove(duplicate, from: playlist, in: context) }
            } else {
                for entry in entries { remove(entry, from: playlist, in: context) }
            }
        }
    }

    private static func normalizeCanonical(_ ordered: [PlaylistEntry], in playlist: Playlist,
                                            context: ModelContext) -> Bool {
        guard ordered.allSatisfy({ entry in
            guard entry.recentPlayCount > 0, let record = entry.record else { return false }
            // Keep the existing legacy Track fallback until metadata migration
            // is complete; zero counters must still run the migration below.
            return !record.title.isEmpty || entry.track == nil
        }) else { return false }
        var groups: [UUID: [PlaylistEntry]] = [:]
        var keys: [UUID] = []
        for entry in ordered {
            guard let key = entry.record?.localID else { return false }
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(entry)
        }
        for (position, key) in keys.enumerated() {
            guard let entries = groups[key], let newest = entries.first else { continue }
            if position < limit {
                let count = entries.reduce(0) { $0 + $1.recentPlayCount }
                if newest.recentPlayCount != count { newest.recentPlayCount = count }
                if newest.position != position { newest.position = position }
                for duplicate in entries.dropFirst() { remove(duplicate, from: playlist, in: context) }
            } else {
                for entry in entries { remove(entry, from: playlist, in: context) }
            }
        }
        return true
    }

    private static func listenCount(_ entries: [PlaylistEntry], resolved: [UUID: Track]) -> Int {
        let legacy = entries.filter { $0.recentPlayCount == 0 }
        var tracks: [UUID: Track] = [:]
        for entry in legacy {
            if let track = entry.track ?? resolved[entry.localID] { tracks[track.localID] = track }
        }
        // Repeated legacy entries may share one Track whose counter already
        // includes those listens; don't multiply that counter by the row count.
        let legacyCount = max(legacy.count, tracks.values.reduce(0) { $0 + max(0, $1.playCount) })
        return entries.reduce(legacyCount) { $0 + max(0, $1.recentPlayCount) }
    }

    private static func snapshot(_ track: Track) -> MusicTrackSnapshot {
        let credits = track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames
        return MusicTrackSnapshot(source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
                                  title: track.name, artists: credits, album: track.albumName,
                                  pictureID: nil, lyricID: nil, duration: track.duration)
    }

    private static func remove(_ entry: PlaylistEntry, from playlist: Playlist, in context: ModelContext) {
        playlist.entries.removeAll { $0 === entry }
        entry.playlist = nil
        context.delete(entry)
    }
}
