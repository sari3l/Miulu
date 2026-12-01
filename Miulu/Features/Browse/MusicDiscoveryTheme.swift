import Foundation

/// Semantic categories resolve against each provider's current public directory.
/// The fallback names stay within the same mood or genre, never "all playlists".
nonisolated enum MusicDiscoveryTheme: String, CaseIterable, Sendable {
    case focus, relax, night, mandarin, pop, electronic, rock, jazz, classical

    var categoryNames: [String] {
        switch self {
        case .focus: ["学习", "工作"]
        case .relax: ["放松", "安静"]
        case .night: ["夜晚", "安静"]
        case .mandarin: ["华语", "国语"]
        case .pop: ["流行"]
        case .electronic: ["电子"]
        case .rock: ["摇滚"]
        case .jazz: ["爵士"]
        case .classical: ["古典"]
        }
    }

    var title: String {
        switch self {
        case .focus: "专注此刻"
        case .relax: "放松一下"
        case .night: "夜深了，慢慢听"
        case .mandarin: "华语好时光"
        case .pop: "流行旋律"
        case .electronic: "电子节拍"
        case .rock: "摇滚时刻"
        case .jazz: "爵士漫游"
        case .classical: "古典片刻"
        }
    }

    var subtitle: String {
        switch self {
        case .focus: "让音乐陪你进入状态"
        case .relax: "给忙碌的一天留一点空白"
        case .night: "留一些安静的旋律给自己"
        case .mandarin: "熟悉的语言，总有新的心动"
        case .pop: "好听的旋律，值得再听一遍"
        case .electronic: "跟着节奏，换一种心情"
        case .rock: "把音量交给吉他与鼓点"
        case .jazz: "在即兴与律动之间停留"
        case .classical: "从一段旋律，走进一部作品"
        }
    }
}
