import Foundation
import SwiftData

enum MockCatalog {
    static func seedIfNeeded(in context: ModelContext) {
        let count = (try? context.fetchCount(FetchDescriptor<Track>())) ?? 0
        guard count == 0 else { return }
        seed(in: context)
        try? context.save()
    }

    static func seed(in context: ModelContext) {
        seedGenres(in: context)

        let 晚风 = artist("晚风与海", bio: "海边城市长大的独立唱作人。", in: context)
        let 北城 = artist("北城电台", bio: "双人电子流行组合。", in: context)
        let 夜列 = artist("夜行列车", bio: "后摇与民谣之间的夜间录音室。", in: context)
        let 山南 = artist("山南", bio: "民谣吉他与低语人声。", in: context)
        let 银杏 = artist("银杏少年", bio: "校园流行，短歌与夏天。", in: context)
        let 河岸 = artist("河岸计划", bio: "城市流行与 R&B。", in: context)
        let 灯塔 = artist("灯塔小姐", bio: "粤语独立流行。", in: context)
        let 回声 = artist("城市回声", bio: "说唱与电子的交叉口。", in: context)

        let 夏天 = album("未命名的夏天", artist: 晚风, year: 2024, genre: "国语流行", daysAgo: 12, in: context)
        addTracks(to: 夏天, artist: 晚风, genre: "国语流行", in: context, titles: [
            ("窗开着", 212), ("晚风经过", 198), ("未命名的夏天", 241), ("汽水", 176), ("回到海边", 233),
        ])

        let 灯火 = album("城市灯火", artist: 北城, year: 2025, genre: "电子", daysAgo: 4, in: context)
        addTracks(to: 灯火, artist: 北城, genre: "电子", in: context, titles: [
            ("绿灯", 189), ("午夜电台", 224), ("回声楼", 205), ("楼顶", 193), ("天亮以前", 248),
        ])

        let 回程 = album("回程票", artist: 夜列, year: 2023, genre: "另类音乐", daysAgo: 40, in: context)
        addTracks(to: 回程, artist: 夜列, genre: "另类音乐", in: context, titles: [
            ("站台", 256), ("夜行列车", 278), ("对面窗户", 231), ("雾", 301), ("终点未到", 267),
        ])

        let 山谷 = album("山谷信札", artist: 山南, year: 2022, genre: "减压", daysAgo: 80, in: context)
        addTracks(to: 山谷, artist: 山南, genre: "减压", in: context, titles: [
            ("晨雾", 188), ("旧木桌", 214), ("给夏天的信", 226), ("下山路", 199),
        ])

        let 操场 = album("操场灯", artist: 银杏, year: 2025, genre: "C-Pop", daysAgo: 2, in: context)
        addTracks(to: 操场, artist: 银杏, genre: "C-Pop", in: context, titles: [
            ("放学铃", 172), ("操场灯", 191), ("自行车", 184), ("便利店", 168), ("暑假作业", 203),
        ])

        let 河 = album("河对岸", artist: 河岸, year: 2024, genre: "R&B", daysAgo: 20, in: context)
        addTracks(to: 河, artist: 河岸, genre: "R&B", in: context, titles: [
            ("低速行驶", 221), ("霓虹", 208), ("两点的出租车", 235), ("慢慢喜欢", 217),
        ])

        let 海旁 = album("海旁", artist: 灯塔, year: 2024, genre: "粤语流行", daysAgo: 18, in: context)
        addTracks(to: 海旁, artist: 灯塔, genre: "粤语流行", in: context, titles: [
            ("天台", 229), ("一盏灯", 211), ("海旁", 244), ("今晚不下雨", 197),
        ])

        let 街区 = album("街区地图", artist: 回声, year: 2025, genre: "嘻哈/说唱", daysAgo: 7, in: context)
        addTracks(to: 街区, artist: 回声, genre: "嘻哈/说唱", in: context, titles: [
            ("南门", 186), ("夜班", 202), ("回声", 195), ("到站", 178), ("街区地图", 219),
        ])

        let allTracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []

        playlist(
            "今日推荐",
            subtitle: "根据你的口味更新",
            kind: .mix,
            featured: true,
            tracks: Array(allTracks.prefix(12)),
            in: context
        )
        playlist(
            "华语私藏",
            subtitle: "晚风与海、银杏少年、山南",
            kind: .playlist,
            featured: true,
            tracks: allTracks.filter { ["国语流行", "C-Pop", "粤语流行"].contains($0.genreName) },
            in: context
        )
        playlist(
            "深夜电台",
            subtitle: "适合戴上耳机的时候",
            kind: .mix,
            featured: true,
            tracks: allTracks.filter { ["电子", "减压", "R&B"].contains($0.genreName) },
            in: context
        )
        playlist(
            "通勤路上",
            subtitle: "把城市当成背景音",
            kind: .playlist,
            featured: true,
            tracks: Array(allTracks.suffix(10)),
            in: context
        )
        playlist(
            "夏日之声",
            subtitle: "开窗、汽水、晚风",
            kind: .playlist,
            featured: true,
            tracks: 夏天.orderedTracks + 操场.orderedTracks,
            in: context
        )
        playlist(
            "我喜欢",
            subtitle: "你点过红心的歌",
            kind: .playlist,
            featured: false,
            user: true,
            tracks: Array(allTracks.prefix(6)),
            in: context
        )

        radio("流行电台", subtitle: "华语流行 24/7", tracks: allTracks.filter { $0.genreName.contains("流行") || $0.genreName == "C-Pop" }, in: context)
        radio("电子电台", subtitle: "午夜之后继续亮着", tracks: allTracks.filter { $0.genreName == "电子" }, in: context)
        radio("民谣与减压", subtitle: "山南与夜间录音", tracks: allTracks.filter { ["减压", "另类音乐"].contains($0.genreName) }, in: context)
        radio("说唱街区", subtitle: "南门到终点", tracks: allTracks.filter { $0.genreName.contains("嘻哈") }, in: context)

        if let first = allTracks.first {
            first.isFavorite = true
            context.insert(PlayEvent(playedAt: .now.addingTimeInterval(-3600), track: first))
        }
        if let second = allTracks.dropFirst().first {
            context.insert(PlayEvent(playedAt: .now.addingTimeInterval(-7200), track: second))
        }
        for track in 操场.orderedTracks.prefix(3) {
            context.insert(PlayEvent(playedAt: .now.addingTimeInterval(-TimeInterval.random(in: 200...8000)), track: track))
        }
    }

    private static func seedGenres(in context: ModelContext) {
        let items: [(String, String)] = [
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
        ]
        for (index, item) in items.enumerated() {
            context.insert(Genre(name: item.0, paletteHex: item.1, sortIndex: index))
        }
    }

    @discardableResult
    private static func artist(_ name: String, bio: String, in context: ModelContext) -> Artist {
        let item = Artist(source: .mock, externalID: name, name: name, bio: bio)
        context.insert(item)
        return item
    }

    @discardableResult
    private static func album(
        _ title: String,
        artist: Artist,
        year: Int,
        genre: String,
        daysAgo: Int,
        in context: ModelContext
    ) -> Album {
        var components = DateComponents()
        components.year = year
        components.month = 6
        components.day = 1
        let item = Album(
            source: .mock,
            externalID: title,
            title: title,
            artworkSeed: title + artist.name,
            releaseDate: Calendar.current.date(from: components),
            genreName: genre,
            addedAt: .now.addingTimeInterval(TimeInterval(-daysAgo * 86_400)),
            artist: artist
        )
        context.insert(item)
        return item
    }

    private static func addTracks(
        to album: Album,
        artist: Artist,
        genre: String,
        in context: ModelContext,
        titles: [(String, TimeInterval)]
    ) {
        let sampleLyrics = """
        夜色慢慢铺开
        耳机里只剩下这一首
        把城市的噪音关在窗外
        """
        for (index, item) in titles.enumerated() {
            let track = Track(
                source: .mock,
                externalID: "\(album.externalID)-\(index + 1)",
                title: item.0,
                duration: item.1,
                trackNumber: index + 1,
                genreName: genre,
                lyrics: index == 0 ? sampleLyrics : "",
                album: album,
                artists: [artist]
            )
            context.insert(track)
        }
    }

    @discardableResult
    private static func playlist(
        _ title: String,
        subtitle: String,
        kind: PlaylistKind,
        featured: Bool,
        user: Bool = false,
        tracks: [Track],
        in context: ModelContext
    ) -> Playlist {
        let item = Playlist(
            source: .mock,
            externalID: title,
            title: title,
            subtitle: subtitle,
            kind: kind,
            isUserCreated: user,
            isFeatured: featured,
            isInLibrary: true
        )
        context.insert(item)
        for (index, track) in tracks.enumerated() {
            context.insert(PlaylistEntry(position: index, playlist: item, track: track))
        }
        return item
    }

    @discardableResult
    private static func radio(_ title: String, subtitle: String, tracks: [Track], in context: ModelContext) -> Playlist {
        playlist(title, subtitle: subtitle, kind: .radio, featured: false, tracks: tracks, in: context)
    }
}
