import Foundation

@main struct MusicLinksProbe {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ name: String) {
            precondition(value, name); checks += 1; print("PASS \(name)")
        }
        for kind in MusicContentLink.Kind.allCases {
            let link = MusicContentLink(kind: kind, source: "qq", identifier: "id:12+34/a", title: "夜曲 & 雨", subtitle: "周杰伦", playbackID: "mid", providerType: 1, lyricID: "123", artwork: "https://example.com/cover.jpg", excerpt: kind == .lyrics ? "微风吹过\n听见回声" : "")
            check(MusicContentLink(url: link.url) == link, "HTTPS \(kind) round trip")
            check(MusicContentLink(url: link.appURL) == link, "miulu \(kind) round trip")
        }
        for invalid in [
            "elk://content/v1/track/qq/123", "https://other.example/v1/track/qq/123",
            "https://miulu.eonsen.app.evil.example/v1/track/qq/123", "http://miulu.eonsen.app/v1/track/qq/123",
            "miulu://content/v1/track/mock/123", "miulu://content/v1/delete/qq/123", "miulu://content/v1/track/qq/display:123",
            "miulu://content/v1/track/qq/123?title=a&title=b", "miulu://content/v1/track/qq/123?autoplay=true",
            "miulu://user@content/v1/track/qq/123", "miulu://content:123/v1/track/qq/123", "miulu://content/v1/track/qq/123#secret",
            "miulu://content/v1/track/qq/%0Aabc", "miulu://content/v1/track/qq/123?artwork=file:///private/image.jpg",
            "miulu://content/v1/track/qq/123?title=" + String(repeating: "x", count: 513),
            "miulu://content/v1/track/qq/123?type=-1", "miulu://content/v1/track/qq/123?type=hello",
            "miulu://content/v1/track/qq/123?artwork=https://user:secret@example.com/cover.jpg"
        ] { check(MusicContentLink(url: URL(string: invalid)!) == nil, "reject \(invalid.prefix(95))") }
        let long = MusicContentLink(kind: .track, source: "qq", identifier: "123", title: String(repeating: "音乐", count: 600), subtitle: "第一行\n第二行")
        check(MusicContentLink(url: long.url) != nil && long.title.utf8.count <= 512 && !long.subtitle.contains("\n"), "generated display metadata stays within parser limits")
        print("PASS \(checks) link checks")
    }
}
