import CryptoKit
import Foundation

/// Snapshot of a catalog track used to resolve a third-party stream.
struct UnblockQuery: Sendable {
    var source: CatalogSource
    var sourceID: String?
    var title: String
    var artistName: String
    var durationMS: Int

    init(_ track: Track) {
        self.source = track.source
        self.sourceID = track.source == .mock || track.externalID.isEmpty
            ? nil
            : track.externalID
        self.title = track.title
        self.artistName = track.artists.first?.name
            ?? track.album?.artist?.name
            ?? ""
        self.durationMS = Int((track.duration * 1000).rounded())
    }
}

/// Native reimplementation of UnblockNeteaseMusic's core providers.
/// Provider order mirrors UnblockNeteaseMusic/server:
/// 1. GD Studio API (the track's real provider id, then a NetEase keyword match)
/// 2. kuwo   — fuzzy search + duration match (±5 s), then convert_url
/// 3. kugou  — fuzzy search + duration match, tracker URL
enum UnblockService {
    struct Resolved: Sendable {
        let url: URL
        let source: String
    }

    static func resolve(_ query: UnblockQuery) async -> Resolved? {
        if let resolved = await gdStudio(query) {
            return resolved
        }
        guard !Task.isCancelled else { return nil }
        if let url = await kuwo(query) {
            return Resolved(url: url, source: "酷我音乐")
        }
        guard !Task.isCancelled else { return nil }
        if let url = await kugou(query) {
            return Resolved(url: url, source: "酷狗音乐")
        }
        return nil
    }

    static func resolve(_ track: Track) async -> Resolved? {
        await resolve(UnblockQuery(track))
    }

    private static func keyword(for query: UnblockQuery) -> String {
        "\(query.title) \(query.artistName)"
            .trimmingCharacters(in: .whitespaces)
    }

    /// UNM's `select`: first of the top 5 within ±5 s of the target duration, else the first.
    private static func selectMatch<T>(_ list: [T], durationMS: Int,
                                       duration: (T) -> Int) -> T? {
        if let match = list.prefix(5).first(where: {
            duration($0) > 0 && abs(duration($0) - durationMS) < 5000
        }) {
            return match
        }
        return list.first
    }

    private static func get(_ urlString: String, userAgent: String = "Mozilla/5.0") async -> Data? {
        guard !Task.isCancelled else { return nil }
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false
        else { return nil }
        return data
    }

    // MARK: - GD Studio

    private static func gdStudio(_ query: UnblockQuery) async -> Resolved? {
        if let sourceID = query.sourceID,
           let url = try? await GDStudioClient.shared.streamURL(
               source: query.source,
               id: sourceID
           ) {
            return Resolved(
                url: url,
                source: "GD 音乐台 · \(query.source.displayName)"
            )
        }

        guard !Task.isCancelled else { return nil }

        let searchTerm = keyword(for: query)
        guard !searchTerm.isEmpty,
              let match = try? await GDStudioClient.shared.search(
                  searchTerm,
                  source: .netease,
                  limit: 5
              ).first,
              let url = try? await GDStudioClient.shared.streamURL(
                  source: .netease,
                  id: match.playbackID
              )
        else { return nil }
        return Resolved(url: url, source: "GD 音乐台 · 网易云音乐")
    }

    // MARK: - kuwo

    private static func kuwo(_ query: UnblockQuery) async -> URL? {
        let encoded = keyword(for: query)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard !encoded.isEmpty else { return nil }
        let searchURL = "https://search.kuwo.cn/r.s?&correct=1&vipver=1&stype=comprehensive&encoding=utf8"
            + "&rformat=json&mobi=1&show_copyright_off=1&searchapi=6&all=\(encoded)"
        guard let data = await get(searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]], content.count >= 2,
              let musicpage = content[1]["musicpage"] as? [String: Any],
              let abslist = musicpage["abslist"] as? [[String: Any]], !abslist.isEmpty
        else { return nil }

        struct KuwoSong {
            let rid: String
            let durationMS: Int
        }
        let songs: [KuwoSong] = abslist.compactMap { item in
            guard let musicrid = item["MUSICRID"] as? String,
                  let rid = musicrid.components(separatedBy: "_").last else { return nil }
            let duration = Int((item["DURATION"] as? String) ?? "") ?? (item["DURATION"] as? Int ?? 0)
            return KuwoSong(rid: rid, durationMS: duration * 1000)
        }
        guard let match = selectMatch(songs, durationMS: query.durationMS, duration: \.durationMS)
        else { return nil }

        let convertURL = "https://antiserver.kuwo.cn/anti.s?type=convert_url&format=mp3&response=url&rid=MUSIC_\(match.rid)"
        guard let body = await get(convertURL, userAgent: "okhttp/3.10.0"),
              let text = String(data: body, encoding: .utf8),
              let range = text.range(of: #"http[^\s$"]+"#, options: .regularExpression),
              let url = URL(string: String(text[range]))
        else { return nil }
        return url
    }

    // MARK: - kugou

    private static func kugou(_ query: UnblockQuery) async -> URL? {
        let encoded = keyword(for: query)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard !encoded.isEmpty else { return nil }
        let searchURL = "https://mobilecdn.kugou.com/api/v3/search/song?format=json&keyword=\(encoded)&page=1&pagesize=10"
        guard let data = await get(searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let info = dataObj["info"] as? [[String: Any]], !info.isEmpty
        else { return nil }

        struct KugouSong {
            let hash: String
            let albumID: String
            let durationMS: Int
        }
        let songs: [KugouSong] = info.compactMap { item in
            guard let hash = item["hash"] as? String else { return nil }
            let albumID = (item["album_id"] as? String) ?? String(item["album_id"] as? Int ?? 0)
            let duration = item["duration"] as? Int ?? 0
            return KugouSong(hash: hash, albumID: albumID, durationMS: duration * 1000)
        }
        guard let match = selectMatch(songs, durationMS: query.durationMS, duration: \.durationMS)
        else { return nil }

        let key = Insecure.MD5.hash(data: Data("\(match.hash)kgcloudv2".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let trackURL = "https://trackercdn.kugou.com/i/v2/?key=\(key)&hash=\(match.hash)"
            + "&appid=1005&pid=2&cmd=25&behavior=play&album_id=\(match.albumID)"
        guard let body = await get(trackURL),
              let obj2 = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let first = kugouStreamURL(obj2),
              let url = URL(string: first)
        else { return nil }
        return url
    }

    private static func kugouStreamURL(_ obj: [String: Any]) -> String? {
        if let urls = obj["url"] as? [String], let first = urls.first, !first.isEmpty {
            return first
        }
        if let url = obj["url"] as? String, !url.isEmpty {
            return url
        }
        return nil
    }
}
