import CryptoKit
import Foundation

/// Snapshot of a catalog track used to resolve a third-party stream.
struct UnblockQuery: Sendable {
    var neteaseID: String?
    var title: String
    var artistName: String
    var durationMS: Int

    init(_ track: Track) {
        let id = track.externalID
        let isNumeric = !id.isEmpty && id.allSatisfy(\.isNumber)
        self.neteaseID = isNumeric ? id : nil
        self.title = track.title
        self.artistName = track.artists.first?.name
            ?? track.album?.artist?.name
            ?? ""
        self.durationMS = Int((track.duration * 1000).rounded())
    }
}

/// Native reimplementation of UnblockNeteaseMusic's core providers.
/// Provider order mirrors UnblockNeteaseMusic/server:
/// 1. pyncmd — GD Studio API (original NetEase id, else keyword search)
/// 2. kuwo   — fuzzy search + duration match (±5 s), then convert_url
/// 3. kugou  — fuzzy search + duration match, tracker URL
enum UnblockService {
    struct Resolved: Sendable {
        let url: URL
        let source: String
    }

    static func resolve(_ query: UnblockQuery) async -> Resolved? {
        if let url = await pyncmd(query) {
            return Resolved(url: url, source: "pyncmd")
        }
        if let url = await kuwo(query) {
            return Resolved(url: url, source: "酷我音乐")
        }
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
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false
        else { return nil }
        return data
    }

    // MARK: - pyncmd

    private static func pyncmd(_ query: UnblockQuery) async -> URL? {
        let id: String
        if let neteaseID = query.neteaseID {
            id = neteaseID
        } else if let searched = await pyncmdSearchID(query) {
            id = searched
        } else {
            return nil
        }
        return await pyncmdURL(id: id)
    }

    private static func pyncmdSearchID(_ query: UnblockQuery) async -> String? {
        let name = keyword(for: query)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard !name.isEmpty else { return nil }
        let searchURL = "https://music-api.gdstudio.xyz/api.php?types=search&source=netease&name=\(name)&count=5&pages=1"
        guard let data = await get(searchURL) else { return nil }
        let idValue: Any?
        if let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            idValue = list.first?["id"]
        } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] {
            idValue = list.first?["id"]
        } else {
            idValue = nil
        }
        if let id = idValue as? String, !id.isEmpty { return id }
        if let id = idValue as? Int { return String(id) }
        if let id = idValue as? Double { return String(Int(id)) }
        return nil
    }

    private static func pyncmdURL(id: String) async -> URL? {
        let urlString = "https://music-api.gdstudio.xyz/api.php?types=url&source=netease&id=\(id)&br=320"
        guard let data = await get(urlString),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let br = bitrate(obj["br"]), br > 0,
              let urlValue = obj["url"] as? String, !urlValue.isEmpty,
              let url = URL(string: urlValue.replacingOccurrences(of: "http://", with: "https://"))
        else { return nil }
        return url
    }

    private static func bitrate(_ value: Any?) -> Int? {
        if let br = value as? Int { return br }
        if let br = value as? Double { return Int(br) }
        if let br = value as? String { return Int(br) }
        return nil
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
