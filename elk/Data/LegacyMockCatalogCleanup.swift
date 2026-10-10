import Foundation
import SwiftData

nonisolated enum LegacyMockCatalogCleanup {
    @MainActor
    static func run(in context: ModelContext) async throws {
        try await LibraryPersistence.write(in: context) {
            try runWithExclusiveAccess(in: context, saveChanges: false)
        }
    }

    /// The caller owns the database write lease and this context's executor.
    /// Startup uses its private context and commits the entire migration once.
    static func runWithExclusiveAccess(in context: ModelContext, saveChanges: Bool = true) throws {
        let mockSource = CatalogSource.mock.rawValue
        let playlists = try context.fetch(
            FetchDescriptor<Playlist>(
                predicate: #Predicate { $0.sourceRaw == mockSource }
            ))
        let tracks = try context.fetch(
            FetchDescriptor<Track>(
                predicate: #Predicate { $0.sourceRaw == mockSource }
            ))
        let albums = try context.fetch(
            FetchDescriptor<Album>(
                predicate: #Predicate { $0.sourceRaw == mockSource }
            ))
        let artists = try context.fetch(
            FetchDescriptor<Artist>(
                predicate: #Predicate { $0.sourceRaw == mockSource }
            ))
        let genres = try context.fetch(FetchDescriptor<Genre>())

        let legacyTracks = tracks.filter(isLegacyTrack)
        let legacyTrackIDs = Set(legacyTracks.map(\.localID))
        let legacyPlaylists = playlists.filter {
            isLegacyPlaylist($0, legacyTrackIDs: legacyTrackIDs)
        }
        let legacyAlbums = albums.filter {
            isLegacyAlbum($0)
                && $0.tracks.allSatisfy { legacyTrackIDs.contains($0.localID) }
        }
        let legacyAlbumIDs = Set(legacyAlbums.map(\.localID))
        let legacyArtists = artists.filter {
            isLegacyArtist($0)
                && $0.tracks.allSatisfy { legacyTrackIDs.contains($0.localID) }
                && $0.albums.allSatisfy { legacyAlbumIDs.contains($0.localID) }
        }
        let legacyGenres = genres.filter(isLegacyGenre)
        let didChange =
            !legacyPlaylists.isEmpty
            || !legacyTracks.isEmpty
            || !legacyAlbums.isEmpty
            || !legacyArtists.isEmpty
            || !legacyGenres.isEmpty

        guard didChange else { return }

        // Delete relationship owners before their referenced catalog objects.
        legacyPlaylists.forEach(context.delete)
        legacyTracks.forEach(context.delete)
        legacyAlbums.forEach(context.delete)
        legacyArtists.forEach(context.delete)
        legacyGenres.forEach(context.delete)
        if saveChanges { try context.save() }
    }

    private static func isLegacyPlaylist(
        _ playlist: Playlist,
        legacyTrackIDs: Set<UUID>
    ) -> Bool {
        let fingerprint = PlaylistFingerprint(
            providerID: playlist.providerID,
            name: playlist.name,
            descriptionText: playlist.descriptionText,
            pictureID: playlist.pictureID,
            kindRaw: playlist.kindRaw,
            ownershipRaw: playlist.ownershipRaw,
            ownerAccountID: playlist.ownerAccountID,
            remoteMutationID: playlist.remoteMutationID,
            isEditable: playlist.isEditable,
            isFeatured: playlist.isFeatured,
            isFavorite: playlist.isFavorite,
            lastSyncedAt: playlist.lastSyncedAt,
            remoteTrackCount: playlist.remoteTrackCount,
            entryCount: playlist.entries.count
        )
        return playlist.sourceRaw == CatalogSource.mock.rawValue
            && playlistFingerprints.contains(fingerprint)
            && playlist.entries.allSatisfy { entry in
                entry.remoteEntryID == nil
                    && entry.track.map { legacyTrackIDs.contains($0.localID) } == true
            }
            && Set(playlist.entries.map(\.position)) == Set(0..<playlist.entries.count)
    }

    private static func isLegacyTrack(_ track: Track) -> Bool {
        let fingerprint = TrackFingerprint(
            providerID: track.providerID,
            playbackID: track.playbackID,
            name: track.name,
            artistNames: track.artistNames,
            albumID: track.albumID,
            albumName: track.albumName,
            providerType: track.providerType,
            pictureID: track.pictureID,
            lyricID: track.lyricID,
            duration: track.duration,
            trackNumber: track.trackNumber,
            discNumber: track.discNumber,
            streamURL: track.streamURL,
            genreName: track.genreName,
            lyrics: track.lyrics,
            translatedLyrics: track.translatedLyrics,
            lyricsProvenance: track.lyricsProvenance,
            lyricsFetchedAt: track.lyricsFetchedAt,
            isInLibrary: track.isInLibrary
        )
        guard track.sourceRaw == CatalogSource.mock.rawValue,
            trackFingerprints.contains(fingerprint),
            let albumSeed = albumSeeds.first(where: { $0.name == track.albumName }),
            let album = track.album,
            matchesAlbumIdentity(album, seed: albumSeed),
            track.artists.count == 1,
            let artist = track.artists.first
        else {
            return false
        }
        return matchesArtistIdentity(artist, seed: albumSeed)
    }

    private static func isLegacyAlbum(_ album: Album) -> Bool {
        let fingerprint = AlbumFingerprint(
            providerID: album.providerID,
            name: album.name,
            genreName: album.genreName
        )
        guard album.sourceRaw == CatalogSource.mock.rawValue,
            albumFingerprints.contains(fingerprint),
            album.pictureID == nil,
            album.isInLibrary,
            let albumSeed = albumSeeds.first(where: { $0.name == album.name }),
            matchesReleaseDate(album.releaseDate, expectedYear: albumSeed.releaseYear),
            let artist = album.artist
        else {
            return false
        }
        return matchesArtistIdentity(artist, seed: albumSeed)
    }

    private static func isLegacyArtist(_ artist: Artist) -> Bool {
        let fingerprint = ArtistFingerprint(
            providerID: artist.providerID,
            name: artist.name,
            bio: artist.bio,
            pictureID: artist.pictureID,
            isInLibrary: artist.isInLibrary
        )
        return artist.sourceRaw == CatalogSource.mock.rawValue
            && artistFingerprints.contains(fingerprint)
    }

    private static func isLegacyGenre(_ genre: Genre) -> Bool {
        genreFingerprints.contains(
            GenreFingerprint(
                name: genre.name,
                artworkSeed: genre.artworkSeed,
                paletteHex: genre.paletteHex,
                sortIndex: genre.sortIndex
            ))
    }

    private static func matchesArtistIdentity(
        _ artist: Artist,
        seed: AlbumSeed
    ) -> Bool {
        artist.sourceRaw == CatalogSource.mock.rawValue
            && artist.providerID == seed.artistName
            && artist.name == seed.artistName
            && artist.bio == seed.artistBio
            && artist.pictureID == nil
            && artist.isInLibrary
    }

    private static func matchesAlbumIdentity(
        _ album: Album,
        seed: AlbumSeed
    ) -> Bool {
        album.sourceRaw == CatalogSource.mock.rawValue
            && album.providerID == seed.name
            && album.name == seed.name
            && album.pictureID == nil
            && album.genreName == seed.genreName
            && album.isInLibrary
            && matchesReleaseDate(album.releaseDate, expectedYear: seed.releaseYear)
            && album.artist.map { matchesArtistIdentity($0, seed: seed) } == true
    }

    private static func matchesReleaseDate(
        _ releaseDate: Date?,
        expectedYear: Int
    ) -> Bool {
        guard let releaseDate else { return false }
        let components = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: releaseDate
        )
        return components.year == expectedYear
            && components.month == 6
            && components.day == 1
    }

    private struct PlaylistFingerprint: Hashable {
        let providerID: String
        let name: String
        let descriptionText: String
        let pictureID: String?
        let kindRaw: String
        let ownershipRaw: String
        let ownerAccountID: String?
        let remoteMutationID: String?
        let isEditable: Bool
        let isFeatured: Bool
        let isFavorite: Bool
        let lastSyncedAt: Date?
        let remoteTrackCount: Int
        let entryCount: Int
    }

    private struct TrackFingerprint: Hashable {
        let providerID: String
        let playbackID: String
        let name: String
        let artistNames: [String]
        let albumID: String?
        let albumName: String
        let providerType: Int?
        let pictureID: String?
        let lyricID: String?
        let duration: TimeInterval
        let trackNumber: Int
        let discNumber: Int
        let streamURL: String?
        let genreName: String
        let lyrics: String
        let translatedLyrics: String
        let lyricsProvenance: String?
        let lyricsFetchedAt: Date?
        let isInLibrary: Bool
    }

    private struct AlbumFingerprint: Hashable {
        let providerID: String
        let name: String
        let genreName: String
    }

    private struct ArtistFingerprint: Hashable {
        let providerID: String
        let name: String
        let bio: String
        let pictureID: String?
        let isInLibrary: Bool
    }

    private struct GenreFingerprint: Hashable {
        let name: String
        let artworkSeed: String
        let paletteHex: String
        let sortIndex: Int
    }

    private struct AlbumSeed {
        let name: String
        let artistName: String
        let artistBio: String
        let releaseYear: Int
        let genreName: String
        let tracks: [TrackSeed]
    }

    private struct TrackSeed {
        let name: String
        let duration: TimeInterval
    }

    private static let sampleLyrics = """
        夜色慢慢铺开
        耳机里只剩下这一首
        把城市的噪音关在窗外
        """

    private static func playlistFingerprint(
        name: String,
        description: String,
        kind: PlaylistKind,
        isFeatured: Bool,
        entryCount: Int
    ) -> PlaylistFingerprint {
        PlaylistFingerprint(
            providerID: name,
            name: name,
            descriptionText: description,
            pictureID: nil,
            kindRaw: kind.rawValue,
            ownershipRaw: PlaylistOwnership.local.rawValue,
            ownerAccountID: nil,
            remoteMutationID: nil,
            isEditable: false,
            isFeatured: isFeatured,
            isFavorite: false,
            lastSyncedAt: nil,
            remoteTrackCount: 0,
            entryCount: entryCount
        )
    }

    private static let playlistFingerprints: Set<PlaylistFingerprint> = [
        playlistFingerprint(
            name: "今日推荐", description: "根据你的口味更新", kind: .mix,
            isFeatured: true, entryCount: 12),
        playlistFingerprint(
            name: "华语私藏", description: "晚风与海、银杏少年、山南", kind: .playlist,
            isFeatured: true, entryCount: 14),
        playlistFingerprint(
            name: "深夜电台", description: "适合戴上耳机的时候", kind: .mix,
            isFeatured: true, entryCount: 13),
        playlistFingerprint(
            name: "通勤路上", description: "把城市当成背景音", kind: .playlist,
            isFeatured: true, entryCount: 10),
        playlistFingerprint(
            name: "夏日之声", description: "开窗、汽水、晚风", kind: .playlist,
            isFeatured: true, entryCount: 10),
        playlistFingerprint(
            name: "流行电台", description: "华语流行 24/7", kind: .radio,
            isFeatured: false, entryCount: 14),
        playlistFingerprint(
            name: "电子电台", description: "午夜之后继续亮着", kind: .radio,
            isFeatured: false, entryCount: 5),
        playlistFingerprint(
            name: "民谣与减压", description: "山南与夜间录音", kind: .radio,
            isFeatured: false, entryCount: 9),
        playlistFingerprint(
            name: "说唱街区", description: "南门到终点", kind: .radio,
            isFeatured: false, entryCount: 5),
    ]

    private static let albumSeeds = [
        AlbumSeed(
            name: "未命名的夏天", artistName: "晚风与海", artistBio: "海边城市长大的独立唱作人。",
            releaseYear: 2024, genreName: "国语流行",
            tracks: [
                TrackSeed(name: "窗开着", duration: 212),
                TrackSeed(name: "晚风经过", duration: 198),
                TrackSeed(name: "未命名的夏天", duration: 241),
                TrackSeed(name: "汽水", duration: 176),
                TrackSeed(name: "回到海边", duration: 233),
            ]),
        AlbumSeed(
            name: "城市灯火", artistName: "北城电台", artistBio: "双人电子流行组合。",
            releaseYear: 2025, genreName: "电子",
            tracks: [
                TrackSeed(name: "绿灯", duration: 189),
                TrackSeed(name: "午夜电台", duration: 224),
                TrackSeed(name: "回声楼", duration: 205),
                TrackSeed(name: "楼顶", duration: 193),
                TrackSeed(name: "天亮以前", duration: 248),
            ]),
        AlbumSeed(
            name: "回程票", artistName: "夜行列车", artistBio: "后摇与民谣之间的夜间录音室。",
            releaseYear: 2023, genreName: "另类音乐",
            tracks: [
                TrackSeed(name: "站台", duration: 256),
                TrackSeed(name: "夜行列车", duration: 278),
                TrackSeed(name: "对面窗户", duration: 231),
                TrackSeed(name: "雾", duration: 301),
                TrackSeed(name: "终点未到", duration: 267),
            ]),
        AlbumSeed(
            name: "山谷信札", artistName: "山南", artistBio: "民谣吉他与低语人声。",
            releaseYear: 2022, genreName: "减压",
            tracks: [
                TrackSeed(name: "晨雾", duration: 188),
                TrackSeed(name: "旧木桌", duration: 214),
                TrackSeed(name: "给夏天的信", duration: 226),
                TrackSeed(name: "下山路", duration: 199),
            ]),
        AlbumSeed(
            name: "操场灯", artistName: "银杏少年", artistBio: "校园流行，短歌与夏天。",
            releaseYear: 2025, genreName: "C-Pop",
            tracks: [
                TrackSeed(name: "放学铃", duration: 172),
                TrackSeed(name: "操场灯", duration: 191),
                TrackSeed(name: "自行车", duration: 184),
                TrackSeed(name: "便利店", duration: 168),
                TrackSeed(name: "暑假作业", duration: 203),
            ]),
        AlbumSeed(
            name: "河对岸", artistName: "河岸计划", artistBio: "城市流行与 R&B。",
            releaseYear: 2024, genreName: "R&B",
            tracks: [
                TrackSeed(name: "低速行驶", duration: 221),
                TrackSeed(name: "霓虹", duration: 208),
                TrackSeed(name: "两点的出租车", duration: 235),
                TrackSeed(name: "慢慢喜欢", duration: 217),
            ]),
        AlbumSeed(
            name: "海旁", artistName: "灯塔小姐", artistBio: "粤语独立流行。",
            releaseYear: 2024, genreName: "粤语流行",
            tracks: [
                TrackSeed(name: "天台", duration: 229),
                TrackSeed(name: "一盏灯", duration: 211),
                TrackSeed(name: "海旁", duration: 244),
                TrackSeed(name: "今晚不下雨", duration: 197),
            ]),
        AlbumSeed(
            name: "街区地图", artistName: "城市回声", artistBio: "说唱与电子的交叉口。",
            releaseYear: 2025, genreName: "嘻哈/说唱",
            tracks: [
                TrackSeed(name: "南门", duration: 186),
                TrackSeed(name: "夜班", duration: 202),
                TrackSeed(name: "回声", duration: 195),
                TrackSeed(name: "到站", duration: 178),
                TrackSeed(name: "街区地图", duration: 219),
            ]),
    ]

    private static let trackFingerprints: Set<TrackFingerprint> = Set(
        albumSeeds.flatMap { album in
            album.tracks.enumerated().map { index, track in
                let providerID = "\(album.name)-\(index + 1)"
                return TrackFingerprint(
                    providerID: providerID,
                    playbackID: providerID,
                    name: track.name,
                    artistNames: [album.artistName],
                    albumID: album.name,
                    albumName: album.name,
                    providerType: nil,
                    pictureID: nil,
                    lyricID: nil,
                    duration: track.duration,
                    trackNumber: index + 1,
                    discNumber: 1,
                    streamURL: nil,
                    genreName: album.genreName,
                    lyrics: index == 0 ? sampleLyrics : "",
                    translatedLyrics: "",
                    lyricsProvenance: nil,
                    lyricsFetchedAt: nil,
                    isInLibrary: true
                )
            }
        }
    )

    private static let albumFingerprints: Set<AlbumFingerprint> = Set(
        albumSeeds.map {
            AlbumFingerprint(
                providerID: $0.name,
                name: $0.name,
                genreName: $0.genreName
            )
        }
    )

    private static let artistFingerprints: Set<ArtistFingerprint> = Set(
        albumSeeds.map {
            ArtistFingerprint(
                providerID: $0.artistName,
                name: $0.artistName,
                bio: $0.artistBio,
                pictureID: nil,
                isInLibrary: true
            )
        }
    )

    private static let genreFingerprints: Set<GenreFingerprint> = Set(
        [
            ("夏日之声", "FF9F1C,FF6B6B,4ECDC4,FFE66D"),
            ("国语流行", "FF4D8D,FF2D55,FF8FB1,C9184A"),
            ("K-Pop", "FF5DA2,FF3D8B,FFC2D4,E31C5F"),
            ("国际流行", "FF2E63,C9184A,FF8FAB,FF4D6D"),
            ("粤语流行", "F72585,B5179E,FF99C8,FF4D8D"),
            ("嘻哈/说唱", "4361EE,3A0CA3,4CC9F0,4895EF"),
            ("C-Pop", "FF4D8D,FF7AA2,FB6F92,FF8FAB"),
            ("ASIA x ASIA", "F72585,7209B7,4CC9F0,F9C74F"),
            ("R&B", "7B2CBF,5A189A,C77DFF,9D4EDD"),
            ("睡觉", "3C096C,240046,7B2CBF,5A189A"),
            ("瞩目之星", "E63946,D00000,FF6B6B,9D0208"),
            ("工作时间", "2D6A4F,40916C,52B788,1B4332"),
            ("古典音乐", "5A189A,3C096C,9D4EDD,7B2CBF"),
            ("减压", "0077B6,00B4D8,48CAE4,023E8A"),
            ("空间音频", "FF006E,C9184A,FF4D6D,D00000"),
            ("热门", "B5E48C,99D98C,D9ED92,52B69A"),
            ("健身", "80B918,55A630,C2F261,2B9348"),
            ("DJ混音精选", "1B9E4B,148F77,2DC653,0D5C3D"),
            ("电子", "38B000,008000,70E000,007200"),
            ("另类音乐", "E9C46A,F4A261,E76F51,E9D8A6"),
        ].enumerated().map { index, item in
            GenreFingerprint(
                name: item.0,
                artworkSeed: item.0,
                paletteHex: item.1,
                sortIndex: index
            )
        })
}
