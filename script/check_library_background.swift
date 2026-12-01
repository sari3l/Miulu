import Foundation
import SwiftData

// The generic deletion/merge matrix is shared with check_library_deletion;
// this file adds the production startup and fail-closed publication contracts.
@main struct LibraryBackgroundChecks {
    @MainActor static func expect(_ value:Bool,_ message:String) {LibraryDeletionChecks.expect(value,message)}
    @MainActor static func seedLegacy(_ url:URL)throws {
        let store=try LibraryDeletionChecks.container(url),context=ModelContext(store)
        context.autosaveEnabled=false
        let favorites=Playlist(source:.mock,providerID:"legacy-favorites",name:"Favorites",kind:.favorites)
        let recent=Playlist(source:.mock,providerID:"legacy-recent",name:"Recent",kind:.recentlyPlayed)
        for (source,count,playlist) in [(CatalogSource.qq,3,favorites),(.netease,4,recent)] {
            let track=Track(source:source,providerID:"legacy-song",playbackID:"legacy-song",name:"Legacy Song",artistNames:["Legacy Artist"],albumName:"Legacy Album",duration:200,isInLibrary:true)
            track.playCount=count;context.insert(PlaylistEntry(position:0,playlist:playlist,track:track))
        }
        try context.save()
    }
    @MainActor static func startup(_ folder:URL)async throws {
        let url=folder.appendingPathComponent("startup.sqlite")
        try seedLegacy(url)
        let store=try LibraryDeletionChecks.container(url),failed=DeletionHooks()
        do {
            _=try await BackgroundLibraryStartup.prepare(in:store,hooks:.init(event:failed.record,beforeSave:{throw DeletionFixtureError.saveFailure}))
            preconditionFailure("Startup failure swallowed")
        } catch DeletionFixtureError.saveFailure {}
        let reader=ModelContext(try LibraryDeletionChecks.container(url))
        expect(try reader.fetchCount(FetchDescriptor<Track>())==2 && reader.fetchCount(FetchDescriptor<PlaylistEntry>())==2,"failed startup preserves every legacy row and exact member count in new SQLite container")
        expect(try reader.fetchCount(FetchDescriptor<LocalTrackRecord>())==0 && failed.saw(.rolledBack) && failed.offMain,"startup failure has no partial durable identity migration and completes off-main")
        let done=DeletionHooks()
        let changed=try await BackgroundLibraryStartup.prepare(in:store,hooks:.init(event:done.record))
        expect(changed && done.saw(.saved) && done.offMain,"production startup reconciliation and save execute on private worker")
        let context=store.mainContext;context.autosaveEnabled=false
        try await LibraryReadStore.reload(in:context)
        let graph=LibraryReadStore.shared(in:context).snapshot
        expect(graph.tracks.count==1 && graph.entries.count==2,"startup publishes merged canonical DTO graph with complete memberships")
        let reopened=ModelContext(try LibraryDeletionChecks.container(url)),records=try reopened.fetch(FetchDescriptor<LocalTrackRecord>())
        expect(try reopened.fetchCount(FetchDescriptor<Track>())==0 && records.count==1,"new container confirms legacy provider rows were physically retired")
        expect(records[0].isFavorite && records[0].playCount==7 && records[0].entries.count==2,"legacy favorites and both source play counts survive migration")
        let restarted=try await BackgroundLibraryStartup.prepare(in:store)
        expect(!restarted,"second startup leaves already migrated store unchanged")
    }
    @MainActor static func recovery(_ folder:URL)async throws {
        let url=folder.appendingPathComponent("recovery.sqlite"),store=try LibraryDeletionChecks.container(url)
        let context=store.mainContext;context.autosaveEnabled=false
        let id=try await LibraryDeletionChecks.write(context) {context,engine in
            let value=try engine.track(LibraryDeletionChecks.song(0),in:context)
            value.title="Original";return value.localID
        }
        let read=LibraryReadStore.shared(in:context),old=read.snapshot
        let selectedID=id
        let pending=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==selectedID})).first!
        do {
            try await LibraryPersistence.withExclusiveAccess(in:context) {
                let result=try await BackgroundLibraryWriter.write(in:store) {context,engine in
                    let record=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==selectedID})).first!
                    engine.capture(record);record.title="Committed background metadata"
                }
                // Deliberate compatibility bypass to test the defensive boundary.
                // This persistent object is never an application display input.
                pending.playCount=99
                try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            }
            preconditionFailure("Dirty context published")
        } catch LibraryReceiptHydrator.HandoffError.pendingChanges {}
        expect(context.hasChanges && pending.playCount==99 && read.snapshot.revision==old.revision,"failed real handoff retains old safe DTO graph and preserves bypassing pending edit")
        var operationRan=false
        do {
            try await LibraryPersistence.withExclusiveAccess(in:context) {operationRan=true}
            preconditionFailure("Failed recovery admitted next writer")
        } catch LibraryReceiptHydrator.HandoffError.pendingChanges {}
        let reader=ModelContext(try LibraryDeletionChecks.container(url))
        let durable=try reader.fetch(FetchDescriptor<LocalTrackRecord>()).first!
        expect(!operationRan && context.hasChanges && durable.playCount==0 && durable.title=="Committed background metadata","recovery failure blocks next baseline save without overwriting committed worker metadata")
        context.rollback() // explicit fixture user's discard, not automatic recovery
        try await LibraryDeletionChecks.write(context) {context,engine in
            let record=try context.fetch(FetchDescriptor<LocalTrackRecord>(predicate:#Predicate {$0.localID==selectedID})).first!
            engine.capture(record);record.playCount+=1
        }
        expect(!context.hasChanges && read.snapshot.tracksByID[id]?.title=="Committed background metadata" && read.snapshot.tracksByID[id]?.playCount==1,"retained receipt recovers before next fresh-ID write and publishes current DTO values")
        expect(old.tracksByID[id]?.title=="Original" && old.tracksByID[id]?.playCount==0,"old immutable display snapshot never becomes a stale persistent reference")
        let final=ModelContext(try LibraryDeletionChecks.container(url))
        expect(try final.fetch(FetchDescriptor<LocalTrackRecord>()).first!.playCount==1,"new SQLite container confirms post-recovery command applies exactly once")
    }
    @MainActor static func main()async throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("miulu-background-dto-\(UUID())")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        if CommandLine.arguments.contains("--performance") {
            try await LibraryDeletionChecks.performance(folder);return
        }
        if !CommandLine.arguments.contains("--background-only") {
            try await LibraryDeletionChecks.largeDeletion(folder)
            try await LibraryDeletionChecks.canonicalMerge(folder)
            try await LibraryDeletionChecks.aliasChains(folder)
        }
        try await startup(folder)
        try await recovery(folder)
        LibraryDeletionChecks.log("Library background checks passed: \(LibraryDeletionChecks.count) assertions")
    }
}
