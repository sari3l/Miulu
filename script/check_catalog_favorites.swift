import Foundation
import SwiftData

nonisolated struct PyncmdArtworkRequest {
    init?(source:CatalogSource,id:String,size:Int){nil}
    var reference:String {""}
}
nonisolated struct MusicCatalogService {
    let registry:MusicSourceRegistry
    func search(_ query:String,sources:[CatalogSource],limit:Int)async->[SourceSearchResult] {[]}
}
@main struct CatalogFavoriteProbe {
    @MainActor static func check(_ condition:Bool,_ message:String) {
        precondition(condition,message);FileHandle.standardOutput.write(Data("PASS: \(message)\n".utf8))
    }
    static func snapshots(_ source:CatalogSource)->(MusicArtistSnapshot,MusicAlbumSnapshot,MusicTrackSnapshot) {
        let artist=MusicArtistSnapshot(source:source,providerID:"artist",name:"Artist")
        let album=MusicAlbumSnapshot(source:source,providerID:"album",title:"Album",artists:[artist])
        return (artist,album,MusicTrackSnapshot(source:source,catalogID:"song",playbackID:"song",title:"Song",artists:["Artist"],album:"Album",pictureID:nil,lyricID:nil,duration:200,artistSnapshots:[artist],albumSnapshot:album))
    }
    @MainActor static func wait(_ condition:()->Bool) async throws {
        let deadline=ContinuousClock.now + .seconds(5)
        while !condition() {precondition(ContinuousClock.now<deadline);try await Task.sleep(for:.milliseconds(1))}
    }
    @MainActor static func main()async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("miulu-favorites-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("store.sqlite")
        let container=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
        let context=ModelContext(container);context.autosaveEnabled=false
        let read=LibraryReadStore.shared(in:context)
        let a=snapshots(.netease),b=snapshots(.qq)
        let artistA=try await CatalogFavoriteStore.artist(a.0,in:context)
        let albumA=try await CatalogFavoriteStore.album(a.1,in:context)
        let artistID=artistA.displayValue!.localID,albumID=albumA.displayValue!.localID
        check(artistA.identityRecord==nil && albumA.identityRecord==nil,"favorite detail returns detached display values")
        try await CatalogFavoriteStore.setFavorite(true,for:.artist(artistID),in:context)
        try await CatalogFavoriteStore.setFavorite(true,for:.album(albumID),in:context)
        try await CatalogFavoriteStore.prepare(tracks:[a.2,b.2],in:context)
        let artistB=try await CatalogFavoriteStore.artist(b.0,in:context)
        let albumB=try await CatalogFavoriteStore.album(b.1,in:context)
        check(artistB.displayValue!.localID==artistID && artistB.displayValue!.isFavorite,"cross-source linked artist retains favorite")
        check(albumB.displayValue!.localID==albumID && albumB.displayValue!.isFavorite,"cross-source linked album retains favorite")
        try await CatalogFavoriteStore.setFavorite(false,for:.artist(artistID),in:context)
        check(read.snapshot.artistsByID[artistID]?.isFavorite==false && read.snapshot.albumsByID[albumID]?.isFavorite==true,"artist and album favorites remain independent")
        try await CatalogFavoriteStore.prepare(tracks:[a.2,b.2],in:context)
        check(!context.hasChanges && read.snapshot.resolve(.artist,id:artistID)==artistID,"repeated preparation keeps canonical identity and no UI pending changes")
        check(read.snapshot.entries.isEmpty,"detail favorites create no playlist membership")
        let other=try await CatalogFavoriteStore.artist(.init(source:.joox,providerID:"different",name:"Artist"),in:context)
        check(other.displayValue!.localID != artistID,"ambiguous same-name artists remain distinct without linkage")
        try await queued(context)
        let reopened=try ModelContainer(for:Schema(MiuluSchema.models),configurations:[ModelConfiguration(url:url,cloudKitDatabase:.none)])
        let reader=ModelContext(reopened)
        check(try reader.fetch(FetchDescriptor<LocalArtistRecord>()).contains {$0.localID==artistID && !$0.isFavorite},"reopened SQLite preserves latest artist preference")
        check(try reader.fetch(FetchDescriptor<LocalAlbumRecord>()).contains {$0.localID==albumID && $0.isFavorite},"reopened SQLite preserves independent album preference")
    }
    @MainActor static func queued(_ context:ModelContext)async throws {
        let read=LibraryReadStore.shared(in:context)
        let ids=try await CatalogSearchImporter.write(in:context) {context,engine in
            let retired=LocalArtistRecord(matchKey:"retired"),survivor=LocalArtistRecord(matchKey:"survivor"),album=LocalAlbumRecord(matchKey:"queued-album")
            retired.name="Retired";survivor.name="Survivor";album.title="Queued"
            context.insert(retired);context.insert(survivor);context.insert(album)
            engine.capture(retired);engine.capture(survivor);engine.capture(album)
            return (retired.localID,survivor.localID,album.localID)
        }
        var release:CheckedContinuation<Void,Never>?,started=false
        let owner=Task {@MainActor in
            try await LibraryPersistence.withExclusiveAccess(in:context) {
                await withCheckedContinuation {release=$0}
                let result=try await BackgroundLibraryWriter.write(in:context.container) {context,engine in
                    let old=try context.fetch(FetchDescriptor<LocalArtistRecord>()).first {$0.localID==ids.0}!
                    engine.capture(old);try engine.recordAlias(.artist,from:ids.0,to:ids.1,in:context);context.delete(old)
                }
                try await LibraryReceiptHydrator.apply(result.receipt,in:context)
            }
        }
        try await wait {release != nil}
        let selected=Task {@MainActor in started=true;try await CatalogFavoriteStore.setFavorite(true,for:.artist(ids.0),in:context)}
        try await wait {started}
        check(read.snapshot.artistsByID[ids.0]?.isFavorite==false && !context.hasChanges,"queued favorite does not mutate before permit")
        release?.resume();release=nil;try await owner.value;try await selected.value
        check(read.snapshot.artistsByID[ids.0]==nil && read.snapshot.artistsByID[ids.1]?.isFavorite==true,"queued old-ID favorite follows durable alias to merged survivor")
        try await CatalogSearchImporter.write(in:context) {context,engine in
            let target=try context.fetch(FetchDescriptor<LocalArtistRecord>()).first {$0.localID==ids.1}!
            engine.capture(target);context.delete(target)
        }
        do {try await CatalogFavoriteStore.setFavorite(true,for:.artist(ids.0),in:context);preconditionFailure("deleted alias target accepted")}
        catch is CancellationError {}
        check(read.snapshot.resolve(.artist,id:ids.0)==nil,"deleted alias terminal cannot resurrect a favorite entity")
        let holder=Task {@MainActor in try await LibraryPersistence.withExclusiveAccess(in:context) {await withCheckedContinuation {release=$0}}}
        try await wait {release != nil};started=false
        let cancelled=Task {@MainActor in started=true;try await CatalogFavoriteStore.toggleFavorite(.album(ids.2),in:context)}
        try await wait {started};cancelled.cancel()
        do {try await cancelled.value;preconditionFailure("cancelled intent wrote")} catch is CancellationError {}
        check(read.snapshot.albumsByID[ids.2]?.isFavorite==false && !context.hasChanges,"cancelled queued favorite leaves state untouched")
        release?.resume();release=nil;try await holder.value
        try await CatalogFavoriteStore.toggleFavorite(.album(ids.2),in:context)
        check(read.snapshot.albumsByID[ids.2]?.isFavorite==true,"next favorite succeeds after cancelled waiter")
        try await CatalogFavoriteStore.setFavorite(false,for:.album(ids.2),in:context)
        let holder2=Task {@MainActor in try await LibraryPersistence.withExclusiveAccess(in:context) {await withCheckedContinuation {release=$0}}}
        try await wait {release != nil}
        let first=Task {try await CatalogFavoriteStore.setFavorite(true,for:.album(ids.2),in:context)}
        let second=Task {try await CatalogFavoriteStore.setFavorite(true,for:.album(ids.2),in:context)}
        await Task.yield();check(read.snapshot.albumsByID[ids.2]?.isFavorite==false && !context.hasChanges,"repeated desired intents do not mutate while gate held")
        release?.resume();release=nil;try await holder2.value;try await first.value;try await second.value
        check(read.snapshot.albumsByID[ids.2]?.isFavorite==true,"duplicate desired true commands are idempotent")
        try await CatalogFavoriteStore.setFavorite(false,for:.album(ids.2),in:context)
        check(read.snapshot.albumsByID[ids.2]?.isFavorite==false && !context.hasChanges,"explicit desired false removes favorite")
    }
}
