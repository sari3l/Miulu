import Foundation

/// The toolbar and its account menu expose the same opt-in providers.
nonisolated enum MusicAccountMenuSources {
    static func visible(appleMusicEnabled: Bool) -> [CatalogSource] {
        appleMusicEnabled ? [.appleMusic, .qq, .netease] : [.qq, .netease]
    }
}
