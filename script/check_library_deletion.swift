import Foundation
import SwiftData

// Boundary declarations required by the core source set. Neither persistence,
// identity, deletion, receipt, nor DTO publication is replaced by these stubs.
@MainActor struct LibraryAlbumGroup { let id: String; let album: Album?; let title: String; let artworkURL: String? }
nonisolated enum LibraryCollectionStore { enum CollectionError: Error { case missingTrack } }
nonisolated struct PyncmdArtworkRequest {
    var reference: String { "" }
    init?(source: CatalogSource, id: String, size: Int) { nil }
}
nonisolated enum DeletionFixtureError: Error { case saveFailure, missing }
actor DeletionGate {
    private var open = false
    private(set) var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { entered = true; if !open { await withCheckedContinuation { waiters.append($0) } } }
    func release() { open = true; let values = waiters; waiters=[]; values.forEach { $0.resume() } }
}
nonisolated final class DeletionHooks: @unchecked Sendable {
    private let condition = NSCondition()
    private var events: [(LibraryWriteHooks.Event,Bool)] = []
    private var waiting = false, open = false
    func record(_ event: LibraryWriteHooks.Event, _ main: Bool) { condition.lock(); events.append((event,main)); condition.unlock() }
    func hold() { condition.lock(); waiting=true; while !open { condition.wait() }; condition.unlock() }
    func release() { condition.lock(); open=true; condition.broadcast(); condition.unlock() }
    var isWaiting: Bool { condition.lock(); defer { condition.unlock() }; return waiting }
    func saw(_ event: LibraryWriteHooks.Event) -> Bool { condition.lock(); defer { condition.unlock() }; return events.contains { $0.0 == event } }
    var offMain: Bool { condition.lock(); defer { condition.unlock() }; return !events.isEmpty && events.allSatisfy { !$0.1 } }
}
nonisolated struct DeletionIDs: Sendable { let target: UUID; let local: UUID; let favorite: UUID; let recent: UUID; let unrelated: UUID }
nonisolated struct MergeIDs: Sendable { let tracks: [UUID]; let albums: [UUID]; let artists: [UUID]; let playlist: UUID; let favorite: UUID }

nonisolated final class DeletionTiming: @unchecked Sendable {
    private let lock=NSLock()
    private var values:[LibraryWriteHooks.Event:ContinuousClock.Instant]=[:]
    private var mains:[Bool]=[]
    func event(_ event:LibraryWriteHooks.Event,_ main:Bool) {lock.lock();values[event] = .now;mains.append(main);lock.unlock()}
    func duration(_ a:LibraryWriteHooks.Event,_ b:LibraryWriteHooks.Event)->Double? {
        lock.lock();defer {lock.unlock()};guard let a=values[a],let b=values[b] else {return nil}
        return Double((b-a).components.seconds)*1000 + Double((b-a).components.attoseconds)/1e15
    }
    var offMain:Bool {lock.lock();defer {lock.unlock()};return !mains.isEmpty && !mains.contains(true)}
}

@MainActor final class DeletionHeartbeatState { var phase="idle"; var gaps:[(Double,String,String)]=[] }

@main struct LibraryDeletionChecks {
    @MainActor static var count=0
    nonisolated static func log(_ message:String) { FileHandle.standardOutput.write(Data((message+"\n").utf8)) }
    @MainActor static func expect(_ value:Bool,_ message:String) { log((value ? "PASS: " : "FAIL: ")+message);precondition(value,message);count+=1 }
    @MainActor static func container(_ url:URL) throws -> ModelContainer {
        try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
    }
    @MainActor static func until(_ body:()async->Bool) async throws {
        let deadline=ContinuousClock.now + .seconds(60)
        while !(await body()) { precondition(ContinuousClock.now < deadline,"Expected deterministic boundary not reached");try await Task.sleep(for:.milliseconds(1)) }
    }
    nonisolated static func song(_ n:Int)->MusicTrackSnapshot {
        let artist=MusicArtistSnapshot(source:.qq,providerID:"artist-\(n%20)",name:"Artist \(n%20)")
        let album=MusicAlbumSnapshot(source:.qq,providerID:"album-\(n%50)",title:"Album \(n%50)",artists:[artist])
        return MusicTrackSnapshot(source:.qq,catalogID:"track-\(n)",playbackID:"play-\(n)",providerType:12,
            title:"Song \(n)",artists:[artist.name],album:album.title,pictureID:nil,lyricID:"lyric-\(n)",duration:200,
            artistSnapshots:[artist],albumSnapshot:album)
    }
    @MainActor static func write<Value:Sendable>(_ context:ModelContext,hooks:LibraryWriteHooks?=nil,
        _ body:@escaping @Sendable(ModelContext,LocalEntityEngine)throws->Value)async throws->Value {
        try await LibraryPersistence.withExclusiveAccess(in:context) {
            let result=try await BackgroundLibraryWriter.write(in:context.container,hooks:hooks,body)
            try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            return result.value
        }
    }
    @MainActor static func apply(_ songs:[MusicTrackSnapshot],playlist:UUID,context:ModelContext,
                                 hooks:LibraryWriteHooks?=nil,ticket:LibraryCommitTicket?=nil)async throws {
        let actual=ticket ?? LibraryCommitTicket()
        try await LibraryPersistence.withExclusiveAccess(in:context) {
            defer { actual.finish() }
            let outcome=try await BackgroundLibraryWriter.apply(songs,to:playlist,source:.qq,ownerAccountID:"qq:A",
                in:context.container,ticket:actual,hooks:hooks)
            switch outcome { case .committed(let receipt): try await LibraryReceiptHydrator.apply(receipt,in:context) }
        }
    }
    @MainActor static func largeDeletion(_ folder:URL)async throws {
        let url=folder.appendingPathComponent("large.store"),store=try container(url),context=store.mainContext
        context.autosaveEnabled=false
        let ids=try await write(context) { context,_ in
            let p=Playlist(source:.qq,providerID:"target",name:"Account",ownership:.account,ownerAccountID:"qq:A",isEditable:true)
            let l=Playlist(source:.mock,providerID:"local",name:"Local",isEditable:true)
            let f=Playlist(source:.mock,providerID:"favorites",name:"Favorites",kind:.favorites)
            let r=Playlist(source:.mock,providerID:"recent",name:"Recent",kind:.recentlyPlayed)
            let q=Playlist(source:.qq,providerID:"other",name:"Other Owner",ownership:.account,ownerAccountID:"qq:B",isEditable:true)
            for value in [p,l,f,r,q] { context.insert(value) }
            return DeletionIDs(target:p.localID,local:l.localID,favorite:f.localID,recent:r.localID,unrelated:q.localID)
        }
        let targetID=ids.target, localID=ids.local
        try await apply((0..<5000).map(song),playlist:ids.target,context:context)
        try await write(context) { context,_ in
            let tracks=try context.fetch(FetchDescriptor<LocalTrackRecord>())
            let first=tracks.first { $0.providerReferences.contains { $0.id.providerID == "track-0" } }!
            first.playCount=7
            for id in [ids.local,ids.favorite,ids.recent,ids.unrelated] {
                let list=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate { $0.localID == id })).first!
                let entry=PlaylistEntry(position:0,playlist:list);entry.record=first;context.insert(entry)
            }
        }
        let read=LibraryReadStore.shared(in:context),old=read.snapshot
        let oldList=old.playlistsByID[ids.target]!,oldEntries=oldList.orderedEntries(in:old)
        let display=oldEntries[0].resolvedTrack(in:old)!
        expect(oldList.count==5000 && display.modelContext==nil && display.entityRecord==nil,"UI retains pure DTO/display values, never a persistent model")
        let keep=[4999,17,33,49,63,80,92,101,303,800]
        let pre=DeletionHooks(),after=DeletionGate(),ticket=LibraryCommitTicket()
        let task=Task { @MainActor in
            try await apply(keep.map(song),playlist:ids.target,context:context,
                hooks:.init(event:{pre.record($0,$1)},beforeSave:{pre.hold()},afterSaved:{await after.wait()}),ticket:ticket)
        }
        try await until { pre.isWaiting }
        let beforeStore=try container(url),before=ModelContext(beforeStore)
        expect(try before.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == targetID})).first!.entries.count==5000,
               "independent SQLite reader sees all old5000 members before single deletion save")
        pre.release();try await until {await after.entered}
        let diskStore=try container(url),disk=ModelContext(diskStore)
        expect(try disk.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == targetID})).first!.entries.count==10,
               "actual background hard deletion is durable before display publication")
        expect(read.snapshot.revision==old.revision && oldList.count==5000 && oldEntries.count==5000 && !display.name.isEmpty,
               "held old DTO and display graph stays readable in saved-to-publication window")
        var queuedRan=false
        let queued=Task { @MainActor in
            try await write(context) { context,_ in
                let p=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == localID})).first!
                p.name="Queued value command"
            }
            queuedRan=true
        }
        task.cancel();ticket.revoke();await Task.yield()
        expect(!queuedRan && !context.hasChanges,"after-save cancellation holds write lease until publication; queued command makes no early dirty state")
        await after.release();try await task.value;try await queued.value
        let current=read.snapshot,list=current.playlistsByID[ids.target]!
        expect(current.revision != old.revision && list.orderedEntries(in:current).map { $0.providerReference?.id.providerID } == keep.map {"track-\($0)"},
               "5000 to10 publishes exact requested order under original ReadStore identity")
        expect(pre.offMain && pre.saw(.saved) && !pre.saw(.rolledBack),"real deletion/save complete off-main without foreground fallback")
        expect(Set(oldList.entryIDs).subtracting(list.entryIDs).allSatisfy {current.entriesByID[$0]==nil},"retired account entry IDs are absent from new read snapshot")
        expect([ids.local,ids.favorite,ids.recent,ids.unrelated].allSatisfy { current.playlistsByID[$0]?.count==1 },"local/favorite/recent/other-owner memberships survive account deletion")
        expect(current.tracks.count==5000 && current.tracks.contains { $0.playCount==7 && $0.isFavorite },"membership deletion preserves canonical history and favorite semantics")
        let revision=current.revision, failure=DeletionHooks()
        do { try await apply([],playlist:ids.target,context:context,hooks:.init(event:{failure.record($0,$1)},beforeSave:{throw DeletionFixtureError.saveFailure}));preconditionFailure("Expected actual save boundary failure") }
        catch DeletionFixtureError.saveFailure {}
        let rollbackStore=try container(url),rollback=ModelContext(rollbackStore)
        expect(read.snapshot.revision==revision && read.snapshot.playlistsByID[ids.target]?.count==10 && !context.hasChanges,"deletion failure retains safe read revision and no main-context pending changes")
        expect(try rollback.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == targetID})).first!.entries.count==10 && failure.saw(.rolledBack) && failure.offMain,
               "real background rollback restores exact durable membership")
        let revoke=LibraryCommitTicket(),cancelled=DeletionHooks()
        do { try await apply([],playlist:ids.target,context:context,hooks:.init(event:{event,main in cancelled.record(event,main);if event == .beforeCommitAdmission {revoke.revoke()}}),ticket:revoke);preconditionFailure("Revoked deletion committed") }
        catch is CancellationError {}
        expect(!cancelled.saw(.saved) && read.snapshot.playlistsByID[ids.target]?.count==10,"revocation before admission never publishes deletion")
        try await apply([],playlist:ids.target,context:context)
        expect(read.snapshot.playlistsByID[ids.target]?.count==0 && oldList.count==5000,"5000-origin playlist becomes empty while retained old display remains independent")
        try await write(context) {context,_ in
            let p=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == targetID})).first!
            context.delete(p)
        }
        expect(read.snapshot.resolve(.playlist,id:ids.target)==nil && read.snapshot.playlistsByID[ids.target]==nil,"parent hard deletion publishes no resurrectable route")
        let finalStore=try container(url),final=ModelContext(finalStore)
        expect(try final.fetchCount(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID == targetID}))==0 && final.fetchCount(FetchDescriptor<PlaylistEntry>())==4,
               "new ModelContainer confirms parent deletion and exactly protected memberships")
    }

    nonisolated static func mergeSong()->MusicTrackSnapshot {
        var artist=MusicArtistSnapshot(source:.qq,providerID:"artist",name:"Merge Artist")
        artist.alternateIDs=[CatalogEntityID(source:.netease,kind:.artist,providerID:"artist")]
        var album=MusicAlbumSnapshot(source:.qq,providerID:"album",title:"Merge Album",artists:[artist])
        album.alternateIDs=[CatalogEntityID(source:.netease,kind:.album,providerID:"album")]
        var song=MusicTrackSnapshot(source:.qq,catalogID:"song",playbackID:"play-song",providerType:12,
            title:"Merge Song",artists:["Merge Artist"],album:"Merge Album",pictureID:nil,lyricID:"lyric-song",duration:200,
            artistSnapshots:[artist],albumSnapshot:album)
        song.alternateProviders=[CatalogTrackReference(id:CatalogEntityID(source:.netease,kind:.track,providerID:"song"),playbackID:"play-song",providerType:12,lyricID:"lyric-song",duration:200)]
        return song
    }

    @MainActor static func canonicalMerge(_ folder:URL)async throws {
        let url=folder.appendingPathComponent("merge.store"),store=try container(url),context=store.mainContext
        context.autosaveEnabled=false
        let ids=try await write(context) { context,_ in
            let list=Playlist(source:.mock,providerID:"library",name:"Library",isEditable:true)
            let favorite=Playlist(source:.mock,providerID:"favorites",name:"Favorites",kind:.favorites)
            context.insert(list);context.insert(favorite)
            var tracks:[UUID]=[],albums:[UUID]=[],artists:[UUID]=[]
            for (offset,source) in [CatalogSource.qq,.netease].enumerated() {
                let artist=LocalArtistRecord(matchKey:"merge-artist-\(offset)")
                artist.name="Merge Artist";artist.isFavorite=offset==1
                artist.providerReferencesData=try JSONEncoder().encode([CatalogEntityID(source:source,kind:.artist,providerID:"artist")])
                let album=LocalAlbumRecord(matchKey:"merge-album-\(offset)")
                album.title="Merge Album";album.artist=artist;album.isFavorite=offset==1
                album.providerReferencesData=try JSONEncoder().encode([CatalogEntityID(source:source,kind:.album,providerID:"album")])
                let record=LocalTrackRecord(matchKey:"merge-track-\(offset)")
                record.title="Merge Song";record.artistNames=[artist.name];record.albumName=album.title;record.duration=200
                record.artists=[artist];record.album=album;record.playCount=offset==0 ? 3 : 4
                record.addedAt=Date(timeIntervalSince1970:Double(offset+1))
                record.localStreamURL=offset==1 ? "file:///fixture.wav" : nil
                record.embeddedLyrics=offset==1 ? "[00:00] preserved lyric" : ""
                let reference=CatalogTrackReference(id:CatalogEntityID(source:source,kind:.track,providerID:"song"),playbackID:"play-song",providerType:12,lyricID:"lyric-song",duration:200)
                record.providerReferencesData=try JSONEncoder().encode([reference])
                context.insert(record)
                let entry=PlaylistEntry(position:offset,playlist:list);entry.record=record;entry.providerReferenceData=try JSONEncoder().encode(reference);context.insert(entry)
                if offset==1 {let marked=PlaylistEntry(position:0,playlist:favorite);marked.record=record;context.insert(marked)}
                let legacyArtist=Artist(source:source,providerID:"artist",name:"Merge Artist")
                legacyArtist.localRecord=artist
                let legacyAlbum=Album(source:source,providerID:"album",name:"Merge Album",artist:legacyArtist)
                legacyAlbum.localRecord=album
                let legacyTrack=Track(source:source,providerID:"song",playbackID:"play-song",providerType:12,name:"Merge Song",artistNames:["Merge Artist"],albumName:"Merge Album",duration:200)
                legacyTrack.localRecord=record;legacyTrack.album=legacyAlbum;legacyTrack.artists=[legacyArtist]
                context.insert(legacyTrack)
                tracks.append(record.localID);albums.append(album.localID);artists.append(artist.localID)
            }
            return MergeIDs(tracks:tracks,albums:albums,artists:artists,playlist:list.localID,favorite:favorite.localID)
        }
        let read=LibraryReadStore.shared(in:context),old=read.snapshot
        let oldTrack=old.displayTrack(id:ids.tracks[1])!,oldAlbum=old.displayAlbum(id:ids.albums[1],includeTracks:true)!
        let oldArtist=old.displayArtist(id:ids.artists[1],includeContent:true)!
        // The compatibility baseline still protects already pending data. UI
        // production code no longer obtains persistent records to make edits.
        let baselineID=ids.tracks[0]
        let baseline=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID == baselineID})).first!
        baseline.playCount=7
        let failure=DeletionHooks()
        do {
            try await write(context,hooks:.init(event:failure.record,beforeSave:{throw DeletionFixtureError.saveFailure})) {context,engine in
                _=try engine.track(mergeSong(),in:context)
            }
            preconditionFailure("Merge save failure was swallowed")
        } catch DeletionFixtureError.saveFailure {}
        let failureReader=ModelContext(try container(url))
        expect(try failureReader.fetchCount(FetchDescriptor<LocalTrackRecord>())==2
               && failureReader.fetchCount(FetchDescriptor<LocalAlbumRecord>())==2
               && failureReader.fetchCount(FetchDescriptor<LocalArtistRecord>())==2
               && failureReader.fetchCount(FetchDescriptor<LibraryIdentityAlias>())==0,
               "failed hard merge restores all three entity families and commits no redirects")
        expect(failure.offMain && failure.saw(.rolledBack) && !context.hasChanges,
               "hard merge failure rolls back on private executor with clean UI context")
        expect(try failureReader.fetch(FetchDescriptor<LocalTrackRecord>()).first {$0.localID==baselineID}?.playCount==7,
               "pre-existing user baseline remains durable when merged transaction fails")
        let hooks=DeletionHooks(),after=DeletionGate(),ticket=LibraryCommitTicket()
        let job=Task { @MainActor in
            try await LibraryPersistence.withExclusiveAccess(in:context) {
                defer {ticket.finish()}
                let result=try await BackgroundLibraryWriter.write(in:store,ticket:ticket,
                    hooks:.init(event:{hooks.record($0,$1)},afterSaved:{await after.wait()})) { context,engine in
                    let song=mergeSong()
                    return try engine.track(song,in:context).localID
                }
                try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            }
        }
        try await until {await after.entered}
        expect(oldTrack.name=="Merge Song" && oldAlbum.name=="Merge Album" && oldArtist.name=="Merge Artist"
               && oldTrack.entityRecord==nil && oldAlbum.entityRecord==nil && oldArtist.entityRecord==nil,
               "old track/album/artist displays remain safe after hard merge before publication")
        let savedStore=try container(url),saved=ModelContext(savedStore)
        expect(try saved.fetchCount(FetchDescriptor<LocalTrackRecord>())==1
               && saved.fetchCount(FetchDescriptor<LocalAlbumRecord>())==1
               && saved.fetchCount(FetchDescriptor<LocalArtistRecord>())==1,
               "real background merge physically deletes duplicate track/album/artist records")
        var queued=false
        let command=Task { @MainActor in
            try await write(context) {context,engine in
                guard let track=try engine.resolve(.track,id:ids.tracks[1],in:context),
                      let album=try engine.resolve(.album,id:ids.albums[1],in:context),
                      let artist=try engine.resolve(.artist,id:ids.artists[1],in:context) else {throw DeletionFixtureError.missing}
                let record=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID == track})).first!
                record.playCount += 1
                try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate:#Predicate {$0.localID == album})).first!.isFavorite=true
                try context.fetch(FetchDescriptor<LocalArtistRecord>(predicate:#Predicate {$0.localID == artist})).first!.isFavorite=true
            };queued=true
        }
        await Task.yield();expect(!queued && !context.hasChanges,"queued old-ID command does not touch persistent values before merge publication")
        job.cancel();ticket.revoke();await after.release();try await job.value;try await command.value
        let current=read.snapshot
        let survivor=current.resolve(.track,id:ids.tracks[1])!,record=current.tracksByID[survivor]!
        expect(survivor==ids.tracks[0] && record.playCount==12 && record.isFavorite,
               "merged counts include saved baseline7 plus old4 and one queued event; favorite preserved")
        expect(Set(record.providerReferences.map(\.id.source))==Set([CatalogSource.qq,.netease])
               && record.providerReferences.allSatisfy {$0.providerType==12}
               && record.localStreamURL=="file:///fixture.wav" && !record.embeddedLyrics.isEmpty,
               "merge retains exact provider endpoints, nonzero type, local stream and embedded lyrics")
        expect(current.albums.count==1 && current.artists.count==1 && current.albums[0].isFavorite && current.artists[0].isFavorite,
               "album and artist favorite state merges and queued retired-ID commands resolve survivor")
        expect(current.entries.count==3 && current.entries.allSatisfy {$0.recordingID==survivor}
               && current.albums[0].trackIDs==[survivor] && current.artists[0].trackIDs==[survivor],
               "all membership and album/artist inverses resolve survivor without duplicate credits")
        expect(hooks.offMain && hooks.saw(.saved) && !hooks.saw(.rolledBack),"canonical merge and real save are executed by production background worker")
        let reopened=try container(url),reader=ModelContext(reopened),snapshot=try LibraryReadSnapshot.capture(in:reader)
        expect(snapshot.resolve(.track,id:ids.tracks[1])==survivor && snapshot.tracksByID[survivor]?.playCount==12
               && snapshot.aliases.count==3,"new ModelContainer reopens hard deletes and durable typed aliases with queued edit intact")
        expect(try reader.fetch(FetchDescriptor<Track>()).allSatisfy {$0.localRecord?.localID==survivor}
               && reader.fetch(FetchDescriptor<Album>()).allSatisfy {$0.localRecord?.localID==current.albums[0].localID}
               && reader.fetch(FetchDescriptor<Artist>()).allSatisfy {$0.localRecord?.localID==current.artists[0].localID},
               "persisted legacy provider variants retarget canonical survivor relationships")
    }

    @MainActor static func aliasChains(_ folder:URL)async throws {
        let url=folder.appendingPathComponent("aliases.sqlite"),store=try container(url),context=store.mainContext
        context.autosaveEnabled=false
        let ids=try await write(context) {context,engine in
            let a=LocalArtistRecord(matchKey:"a"),b=LocalArtistRecord(matchKey:"b"),c=LocalArtistRecord(matchKey:"c")
            a.name="A";b.name="B";c.name="C"
            let album=LocalAlbumRecord(matchKey:"same-uuid-other-kind");album.localID=a.localID;album.title="Typed identity"
            context.insert(a);context.insert(b);context.insert(c);context.insert(album)
            engine.capture(a);engine.capture(b);engine.capture(c);engine.capture(album)
            return [a.localID,b.localID,c.localID]
        }
        for pair in [(ids[0],ids[1]),(ids[1],ids[2])] {
            try await write(context) {context,engine in
                let old=try context.fetch(FetchDescriptor<LocalArtistRecord>()).first {$0.localID==pair.0}!
                engine.capture(old);try engine.recordAlias(.artist,from:pair.0,to:pair.1,in:context);context.delete(old)
            }
        }
        let graph=LibraryReadStore.shared(in:context).snapshot
        expect(graph.resolve(.artist,id:ids[0])==ids[2] && graph.resolve(.artist,id:ids[1])==ids[2],"successive retirement aliases both resolve the final survivor")
        expect(graph.resolve(.album,id:ids[0])==ids[0],"same UUID in another entity kind is not redirected by artist alias")
        let reopened=try container(url),reader=ModelContext(reopened)
        let reopenedGraph=try LibraryReadSnapshot.capture(in:reader)
        expect(reopenedGraph.resolve(.artist,id:ids[0])==ids[2] && reopenedGraph.artists.count==1,"new container preserves compressed alias chain and physical retired deletion")
        try await write(context) {context,engine in
            let target=try context.fetch(FetchDescriptor<LocalArtistRecord>()).first {$0.localID==ids[2]}!
            engine.capture(target);context.delete(target)
        }
        expect(LibraryReadStore.shared(in:context).snapshot.resolve(.artist,id:ids[0])==nil,"alias chain to genuinely deleted terminal is not resurrectable")
    }

    nonisolated static func ms(_ value:Duration)->Double {
        Double(value.components.seconds)*1000 + Double(value.components.attoseconds)/1e15
    }
    @MainActor static func performance(_ folder:URL)async throws {
        let store=try container(folder.appendingPathComponent("timing.sqlite")),context=store.mainContext
        context.autosaveEnabled=false
        let id=try await write(context) {context,_ in
            let value=Playlist(source:.qq,providerID:"timing",name:"Timing",ownership:.account,ownerAccountID:"qq:A")
            context.insert(value);return value.localID
        }
        var results:[[String:Any]]=[]
        func baseline()async throws {
            var gaps:[Double]=[],last=ContinuousClock.now
            for _ in 0..<200 {try await Task.sleep(for:.milliseconds(1));let now=ContinuousClock.now;gaps.append(ms(now-last));last=now}
            results.append(["phase":"idle-baseline","maxGapMS":gaps.max() ?? 0,"ticks":gaps.count])
        }
        try await baseline()
        let songs=(0..<5000).map(song)
        for (name,values,fail) in [("first5000",songs,false),("reduce10",Array(songs.prefix(10)),false),
                                  ("restore5000",songs,false),("delete5000Failure",[],true),("reduce0",[],false)] {
            let pulse=DeletionHeartbeatState()
            let clock=DeletionTiming()
            let heartbeat=Task {@MainActor in
                var last=ContinuousClock.now,previous=pulse.phase
                while !Task.isCancelled {
                    do {try await Task.sleep(for:.milliseconds(1))} catch {break}
                    let now=ContinuousClock.now;pulse.gaps.append((ms(now-last),previous,pulse.phase));last=now;previous=pulse.phase
                }
            }
            try await Task.sleep(for:.milliseconds(5))
            let started=ContinuousClock.now
            var workerMS=0.0,handoffMS=0.0,failed=false
            try await LibraryPersistence.withExclusiveAccess(in:context) {
                let ticket=LibraryCommitTicket();defer {ticket.finish()}
                pulse.phase="worker";let workerStart=ContinuousClock.now
                do {
                    let outcome=try await BackgroundLibraryWriter.apply(values,to:id,source:.qq,ownerAccountID:"qq:A",in:store,ticket:ticket,
                        hooks:.init(event:clock.event,beforeSave:{if fail {throw DeletionFixtureError.saveFailure}}))
                    workerMS=ms(ContinuousClock.now-workerStart);pulse.phase="handoff"
                    let handoffStart=ContinuousClock.now
                    switch outcome {case .committed(let receipt):try await LibraryReceiptHydrator.apply(receipt,in:context)}
                    handoffMS=ms(ContinuousClock.now-handoffStart)
                } catch DeletionFixtureError.saveFailure {failed=true;workerMS=ms(ContinuousClock.now-workerStart)}
                pulse.phase="completed"
            }
            let total=ms(ContinuousClock.now-started)
            try await Task.sleep(for:.milliseconds(5));heartbeat.cancel();await heartbeat.value
            precondition(failed==fail && clock.offMain)
            let expected=name=="reduce10" ? 10:(name=="reduce0" ? 0:5000)
            precondition(LibraryReadStore.shared(in:context).snapshot.playlistsByID[id]?.count==expected)
            let during=pulse.gaps.filter {$0.1 != "idle" || $0.2 != "idle"}
            let maxGap=during.max {$0.0<$1.0}
            var row:[String:Any]=["phase":name,"totalMS":total,"workerMS":workerMS,"handoffMS":handoffMS,
                "maxGapMS":maxGap?.0 ?? 0,"gapFrom":maxGap?.1 ?? "none","gapTo":maxGap?.2 ?? "none",
                "ticks":during.count,"offMain":clock.offMain,"count":expected]
            if let save=clock.duration(.beforeSave,.saved) {row["saveMS"]=save}
            if let rollback=clock.duration(.beforeSave,.rolledBack) {row["rollbackMS"]=rollback}
            results.append(row)
            log("PERFORMANCE_ROW: "+String(decoding:try JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]),as:UTF8.self))
        }
        let data=try JSONSerialization.data(withJSONObject:results,options:[.sortedKeys])
        log("PERFORMANCE_JSON: "+String(decoding:data,as:UTF8.self))
    }

    @MainActor static func main()async throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("miulu-deletion-\(UUID())")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        if CommandLine.arguments.contains("--performance") {try await performance(folder);return}
        try await largeDeletion(folder)
        try await canonicalMerge(folder)
        try await aliasChains(folder)
        log("Library deletion checks passed: \(count) assertions")
    }
}
