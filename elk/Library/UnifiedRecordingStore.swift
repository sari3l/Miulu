import Foundation
import SwiftData

/// The local song is a recording; Track objects are its provider endpoints.
/// All entry points use the catalogue's matching policy, including old saved records.
@MainActor
enum UnifiedRecordingStore {
    static func reconcile(in context: ModelContext) throws {
        let tracks = try context.fetch(FetchDescriptor<Track>()).sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt < $1.addedAt }
            return $0.localID.uuidString < $1.localID.uuidString
        }
        link(tracks, in: context)
    }

    static func attach(_ track: Track, snapshot: MusicTrackSnapshot, in context: ModelContext) throws {
        let key = matchKey(snapshot)
        var records = try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate: #Predicate { $0.matchKey == key }))
        if let existing = track.localRecord, !records.contains(where: { $0 === existing }) { records.append(existing) }
        var seen: Set<UUID> = [track.localID]
        let others = records.flatMap(\.variants).filter { seen.insert($0.localID).inserted }
        link([track] + others, snapshot: snapshot, in: context)
    }

    static func snapshot(_ track: Track) -> MusicTrackSnapshot {
        if let record = track.entityRecord { return LocalEntityStore.snapshot(record) }
        let credits = track.artistNames.isEmpty ? track.artists.map(\.name) : track.artistNames
        var snapshot = MusicTrackSnapshot(source: track.source, catalogID: track.providerID, playbackID: track.playbackID,
                                         providerType: track.providerType, title: track.name, artists: credits,
                                         album: track.albumName, pictureID: track.pictureID, lyricID: track.lyricID,
                                         duration: track.duration)
        snapshot.alternateProviders = references(track.localRecord?.providerReferencesData)
        return snapshot
    }

    private static func link(_ tracks: [Track], snapshot incoming: MusicTrackSnapshot? = nil, in context: ModelContext) {
        let snapshots = tracks.enumerated().map { index, track in
            if index == 0, var incoming {
                incoming.alternateProviders = UnifiedCatalogIdentity.unique(
                    incoming.providerReferences + references(track.localRecord?.providerReferencesData), by: \.searchID)
                return incoming
            }
            return snapshot(track)
        }
        var known: [String: String] = [:]
        for (index, track) in tracks.enumerated() {
            guard let record = track.localRecord else { continue }
            for ref in snapshots[index].providerReferences where known[ref.searchID] == nil {
                known[ref.searchID] = record.localID.uuidString
            }
        }
        for indices in UnifiedCatalogIdentity.recordingGroups(snapshots, knownIdentities: known) {
            let members = indices.map { tracks[$0] }
            let records = UnifiedCatalogIdentity.unique(members.compactMap(\.localRecord), by: \.localID)
                .sorted { $0.localID.uuidString < $1.localID.uuidString }
            let key = matchKey(snapshots[indices[0]])
            let record = records.first ?? LocalTrackRecord(matchKey: key)
            if record.modelContext == nil { context.insert(record) }
            if record.matchKey != key { record.matchKey = key }
            if record.artworkURL == nil {
                record.artworkURL = records.compactMap(\.artworkURL).first
                    ?? members.compactMap { $0.pictureID ?? $0.album?.pictureID }.first
            }
            let refs = mergedReferences(
                records.flatMap { references($0.providerReferencesData) }
                    + indices.flatMap { snapshots[$0].providerReferences })
            if let data = try? JSONEncoder().encode(refs), record.providerReferencesData != data {
                record.providerReferencesData = data
            }
            // Move endpoints, not playlist entries: favorites, counts and provider
            // album routes all survive consolidation under the shared identity.
            for member in members where member.localRecord !== record {
                member.localRecord = record
                if !record.variants.contains(where: { $0 === member }) { record.variants.append(member) }
            }
            for obsolete in records where obsolete !== record && obsolete.variants.isEmpty {
                record.playCount += obsolete.playCount
                for entry in obsolete.entries { entry.record = record }
                context.delete(obsolete)
            }
        }
    }

    private static func matchKey(_ snapshot: MusicTrackSnapshot) -> String {
        "recording:" + (UnifiedCatalogIdentity.recordingKey(title: snapshot.title, artists: snapshot.artists) ?? snapshot.id)
    }

    private static func references(_ data: Data?) -> [CatalogTrackReference] {
        data.flatMap { try? JSONDecoder().decode([CatalogTrackReference].self, from: $0) } ?? []
    }

    private static func mergedReferences(_ values: [CatalogTrackReference]) -> [CatalogTrackReference] {
        var result: [String: CatalogTrackReference] = [:]
        for value in values {
            let previous = result[value.searchID]
            result[value.searchID] = CatalogTrackReference(
                id: value.id, playbackID: value.playbackID,
                providerType: value.providerType ?? previous?.providerType,
                lyricID: value.lyricID ?? previous?.lyricID,
                duration: value.duration.isFinite && value.duration > 0 ? value.duration : (previous?.duration ?? 0))
        }
        return result.values.sorted { $0.searchID < $1.searchID }
    }
}
