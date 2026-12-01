// This file is combined with the existing account fixture boundary declarations.
// All persistence and business commands below are production implementations.
nonisolated final class ReadUpdateHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(LibraryWriteHooks.Event, Bool, ContinuousClock.Instant)] = []
    private var failing = false
    private var held: PlaylistProbeGate?
    func reset() { lock.withLock { events=[]; failing=false; held=nil } }
    func failNextSave() { lock.withLock { failing=true } }
    func holdAfterSave(_ gate: PlaylistProbeGate) { lock.withLock { held=gate } }
    func event(_ phase: LibraryWriteHooks.Event, _ main: Bool) { lock.withLock { events.append((phase,main,.now)) } }
    func beforeSave() throws { if lock.withLock({failing}) { throw PlaylistProbeError.unavailable } }
    func afterSaved() async { if let gate=lock.withLock({held}) { await gate.wait() } }
    var offMain: Bool { lock.withLock { !events.isEmpty && events.allSatisfy {!$0.1} } }
    var hasEvents: Bool { lock.withLock { !events.isEmpty } }
    var saved: Bool { lock.withLock { events.contains {$0.0 == .saved} } }
    var rolledBack: Bool { lock.withLock { events.contains {$0.0 == .rolledBack} } }
    func duration(_ a:LibraryWriteHooks.Event,_ b:LibraryWriteHooks.Event)->Double? {
        lock.withLock {
            guard let first=events.first(where:{$0.0==a})?.2, let last=events.last(where:{$0.0==b})?.2 else {return nil}
            return ReadUpdateProbe.ms(last-first)
        }
    }
}
@main struct ReadUpdateProbe {
    @MainActor static var assertions=0
    nonisolated static func log(_ value:String) { FileHandle.standardOutput.write(Data((value+"\n").utf8)) }
    @MainActor static func expect(_ condition:Bool,_ message:String) {
        log((condition ? "PASS: ":"FAIL: ")+message);precondition(condition,message);assertions+=1
    }
    nonisolated static func ms(_ d:Duration)->Double {Double(d.components.seconds)*1000+Double(d.components.attoseconds)/1e15}
    nonisolated static func song(_ n:Int)->MusicTrackSnapshot {
        let artist=MusicArtistSnapshot(source:.qq,providerID:"dense-artist",name:"Dense Artist")
        let album=MusicAlbumSnapshot(source:.qq,providerID:"dense-album",title:"Dense Album",artists:[artist])
        return MusicTrackSnapshot(source:.qq,catalogID:"fast-\(n)",playbackID:"fast-play-\(n)",providerType:12,
            title:"Fast Song \(n)",artists:[artist.name],album:album.title,pictureID:nil,lyricID:"fast-lyric-\(n)",duration:200,
            artistSnapshots:[artist],albumSnapshot:album)
    }
    @MainActor static func fullWrite<T:Sendable>(_ context:ModelContext,
        _ body:@escaping @Sendable(ModelContext,LocalEntityEngine)throws->T)async throws->T {
        try await LibraryPersistence.withExclusiveAccess(in:context) {
            let result=try await BackgroundLibraryWriter.write(in:context.container,body)
            try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            return result.value
        }
    }
    @MainActor static func scopedWrite<T:Sendable>(_ context:ModelContext,scope:LibraryReadUpdateScope,
        _ body:@escaping @Sendable(ModelContext,LocalEntityEngine)throws->T)async throws->LibraryWriteReceipt {
        try await LibraryPersistence.withExclusiveAccess(in:context) {
            let base=try await LibraryReadStore.snapshotWithExclusiveAccess(in:context)
            let result=try await BackgroundLibraryWriter.write(in:context.container,baseline:base,readScope:scope,body)
            try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            return result.receipt
        }
    }
    @MainActor static func seedDenseFavorites(_ context:ModelContext,using library:LibraryCollectionStore)async throws {
        let id=try await library.favoritesPlaylist(in:context).localID
        try await fullWrite(context) {context,_ in
            let favorites=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID==id})).first!
            for entry in Array(favorites.entries) {
                entry.playlist=nil;entry.record=nil;context.delete(entry)
            }
            let tracks=try context.fetch(FetchDescriptor<LocalTrackRecord>()).sorted {$0.localID.uuidString<$1.localID.uuidString}
            for (position,record) in tracks.enumerated() {
                let entry=PlaylistEntry(position:position,playlist:favorites);entry.record=record;context.insert(entry)
            }
        }
    }
    nonisolated static func diskSnapshot(_ url:URL)async throws->LibraryReadSnapshot {
        try await Task.detached {
            precondition(!Thread.isMainThread)
            let store=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
            let context=ModelContext(store);context.autosaveEnabled=false
            return try LibraryReadSnapshot.capture(in:context)
        }.value
    }
    nonisolated static func rows<T:Encodable>(_ values:[T],unorderedKeys:Set<String>=[])throws->[String:Data] {
        let encoder=JSONEncoder()
        return try Dictionary(uniqueKeysWithValues:values.map { value in
            var object=try JSONSerialization.jsonObject(with:encoder.encode(value)) as! [String:Any]
            for key in unorderedKeys {if let ids=object[key] as? [String] {object[key]=ids.sorted()}}
            return (object["localID"] as! String,try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys]))
        })
    }
    @MainActor static func oracle(_ context:ModelContext,url:URL,label:String)async throws {
        let actual=LibraryReadStore.shared(in:context).snapshot
        let expected=try await diskSnapshot(url)
        expect(try rows(actual.tracks)==rows(expected.tracks),label+": all track fields/credit order/endpoints equal independent SQLite capture")
        // SQLite inverse to-many arrays have no persisted order. Forward credit
        // and playlist order remain exact; only these three inverses use sets.
        expect(try rows(actual.albums,unorderedKeys:["trackIDs"])==rows(expected.albums,unorderedKeys:["trackIDs"])
            && rows(actual.artists,unorderedKeys:["trackIDs","albumIDs"])==rows(expected.artists,unorderedKeys:["trackIDs","albumIDs"]),
            label+": complete album/artist metadata and inverse memberships equal")
        expect(try rows(actual.playlists)==rows(expected.playlists) && rows(actual.entries)==rows(expected.entries)
            && rows(actual.genres)==rows(expected.genres),label+": exact playlist order/entries/genres equal")
        expect(Set(actual.aliases)==Set(expected.aliases)
            && actual.playlistIDsByRecordingID==expected.playlistIDsByRecordingID
            && actual.playlistIDsByProviderSearchID==expected.playlistIDsByProviderSearchID,
            label+": aliases and both menu membership indices equal")
        expect(actual.savedLibraryContentSignature==expected.savedLibraryContentSignature
            && actual.savedLibraryStatisticsSignature==expected.savedLibraryStatisticsSignature
            && actual.playlistCardSignatures==expected.playlistCardSignatures,
            label+": content/statistics/card invalidation signatures equal")
        expect(actual.recentEntries==expected.recentEntries && actual.favoriteEntries==expected.favoriteEntries
            && actual.playlistsByName.map(\.localID)==expected.playlistsByName.map(\.localID)
            && actual.favoriteAlbums.map(\.localID)==expected.favoriteAlbums.map(\.localID)
            && actual.favoriteArtists.map(\.localID)==expected.favoriteArtists.map(\.localID),
            label+": derived recent/favorite/header ordering equal")
    }
    @MainActor static func until(_ body:()async->Bool)async throws {
        let end=ContinuousClock.now + .seconds(90)
        while !(await body()) {precondition(ContinuousClock.now<end,"Expected controlled boundary");try await Task.sleep(for:.milliseconds(2))}
    }
    @MainActor static func denseFailure(_ context:ModelContext,library:LibraryCollectionStore,
        hooks:ReadUpdateHooks,url:URL)async throws {
        let read=LibraryReadStore.shared(in:context),before=read.snapshot
        let first=before.favoriteEntries.first!
        hooks.reset();hooks.failNextSave()
        do {try await library.toggleFavorite(before.displayTrack(id:first.recordingID!)!,in:context);preconditionFailure("Expected dense deletion rollback")}
        catch PlaylistProbeError.unavailable {}
        expect(hooks.rolledBack && hooks.offMain && !context.hasChanges && read.snapshot.revision==before.revision
            && read.snapshot.favoriteEntries==before.favoriteEntries,"failed5000-favorite deletion preserves exact IDs/order/counters and safe read revision")
        try await oracle(context,url:url,label:"dense-delete-rollback")
        hooks.reset()
    }
    @MainActor static func measure(_ name:String,hooks:ReadUpdateHooks,
        _ body:()async throws->Void)async throws->[String:Any] {
        hooks.reset()
        var gaps:[Double]=[]
        let pulse=Task {@MainActor in
            var last=ContinuousClock.now
            while !Task.isCancelled {
                do {try await Task.sleep(for:.milliseconds(1))}catch {break}
                let now=ContinuousClock.now;gaps.append(ms(now-last));last=now
            }
        }
        try await Task.sleep(for:.milliseconds(5))
        let start=ContinuousClock.now
        try await body()
        let total=ms(ContinuousClock.now-start)
        try await Task.sleep(for:.milliseconds(5));pulse.cancel();await pulse.value
        var result:[String:Any]=["phase":name,"totalMS":total,"maxGapMS":gaps.max() ?? 0,"ticks":gaps.count]
        if hooks.hasEvents {result["offMain"]=hooks.offMain}
        else {result["threadEvidence"]="API does not expose hooks; actual shared writer checked separately"}
        if let value=hooks.duration(.entry,.identityWork) {result["bodyMS"]=value}
        if let value=hooks.duration(.identityWork,.beforeSave) {result["receiptMS"]=value}
        if let value=hooks.duration(.beforeSave,.saved) {result["saveMS"]=value}
        if let value=hooks.duration(.entry,.saved) {result["workerUntilSavedMS"]=value}
        log("SMALL_WRITE_ROW: "+String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]),as:UTF8.self))
        return result
    }
    @MainActor static func main()async throws {
        let denseFailureMode=CommandLine.arguments.contains("--dense-favorites-failure")
        let dense=CommandLine.arguments.contains("--dense-favorites") || denseFailureMode
        let performance=CommandLine.arguments.contains("--performance") || dense
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("miulu-read-update-\(UUID())")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        let url=folder.appendingPathComponent("library.sqlite")
        let hooks=ReadUpdateHooks(),service=PlaylistFixtureService(.qq)
        let fixture=try PlaylistFixture([.qq:service],diskURL:url,
            writeHooks:.init(event:hooks.event,beforeSave:hooks.beforeSave,afterSaved:hooks.afterSaved))
        let context=fixture.context,library=fixture.library
        let account=MusicSourceAccount(source:.qq,userID:"one",nickname:"one",avatarURL:nil)
        let handle=try await fixture.addPlaylist("large",account:account)
        log("SCENARIO: seed5000-dense")
        try await AccountPlaylistImporter.apply((0..<5000).map(song),to:handle,in:context)
        let id=handle.localID
        try await fullWrite(context) {context,_ in
            let p=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID==id})).first!
            p.ownership = .local;p.source = .mock
        }
        let read=LibraryReadStore.shared(in:context),old=read.snapshot
        let trackID=old.playlistsByID[id]!.orderedEntries(in:old)[0].recordingID!
        let display=old.displayTrack(id:trackID)!
        let initialCount=display.playCount
        if !performance {expect(old.tracks.count==5000 && display.modelContext==nil,"seed uses5000 actual canonical rows and immutable UI values")}
        if dense {
            try await seedDenseFavorites(context,using:library)
            if denseFailureMode {try await denseFailure(context,library:library,hooks:hooks,url:url)}
            let firstFavorite=read.snapshot.favoriteEntries.first!
            var row=try await measure("removeFrom5000Favorites",hooks:hooks) {
                try await library.toggleFavorite(read.snapshot.displayTrack(id:firstFavorite.recordingID!)!,in:context)
            }
            row["removedPosition"]=firstFavorite.position
            expect(read.snapshot.favoriteEntries.count==4999,"dense favorite removal preserves4999 exact remaining entries")
            try await oracle(context,url:url,label:"dense-favorites")
            log("SMALL_WRITE_JSON: "+String(decoding:try JSONSerialization.data(withJSONObject:[row],options:[.sortedKeys]),as:UTF8.self));return
        }
        if !performance {
            expect(!read.snapshot.playlists.contains {$0.kind == .favorites || $0.kind == .recentlyPlayed},
                "adversarial base has canonical5000 but no system collection parents")
            hooks.reset();hooks.failNextSave()
            do {try await library.toggleFavorite(display,in:context);preconditionFailure("Expected first-favorite save failure")}
            catch PlaylistProbeError.unavailable {}
            expect(hooks.rolledBack && hooks.offMain && read.snapshot.revision==old.revision
                && !read.snapshot.playlists.contains {$0.kind == .favorites},
                "new favorite parent+entry failed commit publishes nothing and rolls back")
            try await oracle(context,url:url,label:"first-favorite-failed")
            hooks.reset();hooks.failNextSave()
            do {_ = try await library.recordRecent(display,in:context);preconditionFailure("Expected first-history save failure")}
            catch PlaylistProbeError.unavailable {}
            expect(hooks.rolledBack && hooks.offMain && read.snapshot.revision==old.revision
                && read.snapshot.tracksByID[trackID]?.playCount==initialCount
                && !read.snapshot.playlists.contains {$0.kind == .recentlyPlayed},
                "new recent parent+entry+counter failed commit rolls back atomically")
            try await oracle(context,url:url,label:"first-history-failed")
            hooks.reset()
        }
        var measurements:[[String:Any]]=[]
        var baseline:[Double]=[],last=ContinuousClock.now
        for _ in 0..<200 {try await Task.sleep(for:.milliseconds(1));let now=ContinuousClock.now;baseline.append(ms(now-last));last=now}
        measurements.append(["phase":"idle-baseline","maxGapMS":baseline.max() ?? 0,"ticks":baseline.count])
        measurements.append(try await measure("rename5000",hooks:hooks) {
            try await library.updateLocalPlaylist(read.snapshot.playlistsByID[id]!,name:"Renamed",description:"new description",in:context)
        })
        if !performance {try await oracle(context,url:url,label:"rename")}
        measurements.append(try await measure("favorite5000",hooks:hooks) {try await library.toggleFavorite(display,in:context)})
        if !performance {try await oracle(context,url:url,label:"favorite-on")}
        if !performance {
            try await fullWrite(context) {context,_ in
                let favorite=try context.fetch(FetchDescriptor<Playlist>()).first {$0.kind == .favorites}!
                let record=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==trackID})).first!
                let duplicate=PlaylistEntry(position:1,playlist:favorite);duplicate.record=record;context.insert(duplicate)
            }
            let duplicate=try await scopedWrite(context,scope:.systemCollection(.favorites)) {context,_ in
                let favorite=try context.fetch(FetchDescriptor<Playlist>()).first {$0.kind == .favorites}!
                let rows=favorite.entries.sorted {$0.position<$1.position}
                precondition(rows.count==2)
                rows[0].playlist=nil;rows[0].record=nil;context.delete(rows[0]);rows[1].position=0
            }
            expect(duplicate.usedIncrementalSnapshot && read.snapshot.favoriteEntries.count==1
                && read.snapshot.tracksByID[trackID]?.isFavorite==true,
                "same-record duplicate2to1 remains favorite despite unchanged membership set")
            try await oracle(context,url:url,label:"duplicate2to1")
        }
        measurements.append(try await measure("history5000",hooks:hooks) {
            _ = try await library.recordRecent(display,in:context,playedAt:Date(timeIntervalSince1970:1700000000))
        })
        if !performance {try await oracle(context,url:url,label:"history")}
        let albumID=read.snapshot.tracksByID[trackID]!.albumID!
        let artistID=read.snapshot.tracksByID[trackID]!.artistIDs[0]
        measurements.append(try await measure("albumFavorite5000",hooks:hooks) {
            try await CatalogFavoriteStore.setFavorite(true,for:.album(albumID),in:context)
        })
        if !performance {try await oracle(context,url:url,label:"album-favorite")}
        measurements.append(try await measure("artistFavorite5000",hooks:hooks) {
            try await CatalogFavoriteStore.setFavorite(true,for:.artist(artistID),in:context)
        })
        if !performance {try await oracle(context,url:url,label:"artist-favorite")}
        if performance {
            log("SMALL_WRITE_JSON: "+String(decoding:try JSONSerialization.data(withJSONObject:measurements,options:[.sortedKeys]),as:UTF8.self));return
        }
        expect(old.playlistsByID[id]?.name=="large" && display.playCount==initialCount && old.tracksByID[trackID]?.isFavorite==false,
            "held DTO/display graph remains unchanged after consecutive successful commands")
        expect(read.snapshot.playlistsByID[id]?.name=="Renamed" && read.snapshot.tracksByID[trackID]?.isFavorite==true
            && read.snapshot.tracksByID[trackID]?.playCount==initialCount+1,"consecutive scopes retain previous header/favorite/statistic changes")
        hooks.reset()
        try await library.toggleFavorite(read.snapshot.displayTrack(id:trackID)!,in:context)
        try await oracle(context,url:url,label:"favorite-off")
        expect(read.snapshot.tracksByID[trackID]?.isFavorite==false,"deleting favorites entry updates canonical flag and membership")

        // A compatibility edit before the gate is a durable baseline; its
        // publication must precede constructing the next incremental base.
        let record=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==trackID})).first!
        record.playCount=40;record.title="Baseline user title"
        try await library.updateLocalPlaylist(read.snapshot.playlistsByID[id]!,name:"After baseline",description:"baseline preserved",in:context)
        expect(!context.hasChanges && read.snapshot.tracksByID[trackID]?.playCount==40
            && read.snapshot.tracksByID[trackID]?.title=="Baseline user title","baseline save publishes shared-object pending edits before incremental rename")
        try await oracle(context,url:url,label:"baseline-edit")

        let preserved=read.snapshot
        hooks.reset();hooks.failNextSave()
        do {try await library.updateLocalPlaylist(read.snapshot.playlistsByID[id]!,name:"Must rollback",description:"",in:context);preconditionFailure("Expected save failure")}
        catch PlaylistProbeError.unavailable {}
        expect(hooks.rolledBack && hooks.offMain && read.snapshot.revision==preserved.revision && !context.hasChanges,
            "small-write precommit failure rolls back off-main and never publishes")
        try await oracle(context,url:url,label:"failed-rename")

        hooks.reset();let savedGate=PlaylistProbeGate();hooks.holdAfterSave(savedGate)
        let first=Task {@MainActor in try await library.updateLocalPlaylist(read.snapshot.playlistsByID[id]!,name:"Saved once",description:"",in:context)}
        try await until {await savedGate.entries>0}
        let second=Task {@MainActor in try await library.toggleFavorite(read.snapshot.displayTrack(id:trackID)!,in:context)}
        await Task.yield();first.cancel()
        expect(!context.hasChanges && read.snapshot.revision==preserved.revision,"saved-before-handoff queued favorite changes neither baseline nor old read graph")
        await savedGate.release();try await first.value;try await second.value
        expect(read.snapshot.playlistsByID[id]?.name=="Saved once" && read.snapshot.tracksByID[trackID]?.isFavorite==true,
            "post-save cancellation still publishes before queued favorite based on latest revision")
        try await oracle(context,url:url,label:"post-save-cancel-queue")
        hooks.reset()
        let header=try await scopedWrite(context,scope:.playlistHeader(id)) {context,engine in
            let value=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID==id})).first!
            engine.captureHeader(value);value.descriptionText="Narrow header proof"
        }
        expect(header.usedIncrementalSnapshot && header.expectedBaseRevision != nil,"header scope actually uses an incremental receipt")
        try await oracle(context,url:url,label:"direct-header")
        let system=try await scopedWrite(context,scope:.systemCollection(.recentlyPlayed)) {context,_ in
            let value=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==trackID})).first!
            value.playCount += 1
            let recent=try context.fetch(FetchDescriptor<Playlist>()).first {$0.kind == .recentlyPlayed}!
            let entry=recent.entries.first!;entry.recentPlayCount += 1;entry.lastPlayedAt=Date(timeIntervalSince1970:1700000001)
        }
        expect(system.usedIncrementalSnapshot,"existing-canonical recent scope actually uses an incremental receipt")
        try await oracle(context,url:url,label:"direct-recent")
        let canonical=try await scopedWrite(context,scope:.canonicalFavorite(.album,albumID)) {context,engine in
            let value=try context.fetch(FetchDescriptor<LocalAlbumRecord>(predicate:#Predicate {$0.localID==albumID})).first!
            engine.capture(value);value.isFavorite=false
        }
        expect(canonical.usedIncrementalSnapshot,"canonical album scope actually uses an incremental receipt")
        try await oracle(context,url:url,label:"direct-canonical")
        let unknown=try await scopedWrite(context,scope:.playlistHeader(id)) {context,_ in
            let value=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==trackID})).first!
            value.title="Unanticipated metadata"
        }
        expect(!unknown.usedIncrementalSnapshot,"out-of-scope canonical metadata safely selects background full capture")
        try await oracle(context,url:url,label:"unknown-full")

        let prior=read.snapshot
        do {
            try await LibraryPersistence.withExclusiveAccess(in:context) {
                let result=try await BackgroundLibraryWriter.write(in:context.container,baseline:old,readScope:.playlistHeader(id)) {context,engine in
                    let value=try context.fetch(FetchDescriptor<Playlist>(predicate:#Predicate {$0.localID==id})).first!
                    engine.captureHeader(value);value.name="Committed against stale base"
                }
                expect(result.receipt.usedIncrementalSnapshot,"adversarial stale baseline reaches the genuine delta handoff guard")
                try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            }
            preconditionFailure("Expected stale baseline refusal")
        } catch LibraryReadStore.PublicationError.staleReadBaseline {}
        expect(read.snapshot.revision==prior.revision,"stale incremental graph cannot overwrite newer published values")
        try await LibraryPersistence.barrier(in:context)
        expect(read.snapshot.playlistsByID[id]?.name=="Committed against stale base"
            && read.snapshot.tracksByID[trackID]?.title=="Unanticipated metadata",
            "mandatory full-read recovery preserves committed header and newer canonical metadata")
        try await oracle(context,url:url,label:"stale-base-recovery")
        try await seedDenseFavorites(context,using:library)
        try await denseFailure(context,library:library,hooks:hooks,url:url)
        let firstFavorite=read.snapshot.favoriteEntries.first!
        _ = try await measure("removeFrom5000Favorites",hooks:hooks) {
            try await library.toggleFavorite(read.snapshot.displayTrack(id:firstFavorite.recordingID!)!,in:context)
        }
        expect(read.snapshot.favoriteEntries.count==4999,"dense favorite removal preserves4999 members")
        try await oracle(context,url:url,label:"dense-favorites")
        hooks.reset()
        log("Read update checks passed: \(assertions) assertions")
    }
}
