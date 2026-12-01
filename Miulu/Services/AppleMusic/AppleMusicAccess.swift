import Foundation
import MusicKit
import Observation

/// System permission belongs to this device, not to the QR/Keychain account store.
@Observable
@MainActor
final class AppleMusicAccess {
    static let shared = AppleMusicAccess()
    private(set) var status = MusicAuthorization.currentStatus
    private(set) var canPlayCatalog: Bool?
    private(set) var hasCloudLibrary: Bool?
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    private(set) var recommendationSessionID: String?

    func authorize() async {
        guard MusicExperimentStore.shared.appleMusicEnabled, !isWorking else { return }
        status = MusicAuthorization.currentStatus
        guard status == .notDetermined else {
            await refresh()
            return
        }
        isWorking = true
        defer { isWorking = false }
        status = await MusicAuthorization.request()
        await updateStatus()
    }

    func refresh() async {
        guard MusicExperimentStore.shared.appleMusicEnabled, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        await updateStatus()
    }

    func connectLibrary(using accounts: MusicAccountStore) async {
        guard MusicExperimentStore.shared.appleMusicEnabled, !isWorking else { return }
        if isAuthorized { await refresh() } else { await authorize() }
        guard MusicExperimentStore.shared.appleMusicEnabled else { return }
        isWorking = true
        defer { isWorking = false }
        await accounts.refreshSystemAccount(for: .appleMusic)
        if let error = accounts.synchronizationErrors[.appleMusic] { errorMessage = error }
    }

    private func updateStatus() async {
        status = MusicAuthorization.currentStatus
        errorMessage = nil
        canPlayCatalog = nil
        hasCloudLibrary = nil
        guard MusicExperimentStore.shared.appleMusicEnabled, status == .authorized else {
            recommendationSessionID = nil
            return
        }
        do {
            let subscription = try await MusicSubscription.current
            // A permission change during the request must not restore stale access.
            status = MusicAuthorization.currentStatus
            if isAuthorized, MusicExperimentStore.shared.appleMusicEnabled {
                canPlayCatalog = subscription.canPlayCatalogContent
                hasCloudLibrary = subscription.hasCloudLibraryEnabled
                let provider = MusicDataRequest.tokenProvider
                let developer = try await provider.developerToken(options: [])
                let user = try await provider.userToken(for: developer, options: [])
                guard MusicExperimentStore.shared.appleMusicEnabled,
                      MusicAuthorization.currentStatus == .authorized else {
                    recommendationSessionID = nil
                    return
                }
                recommendationSessionID = AppleMusicLibrarySession(developerToken: developer, userToken: user).sessionID
            }
        } catch {
            status = MusicAuthorization.currentStatus
            errorMessage = error.localizedDescription
            recommendationSessionID = nil
        }
    }

    var isAuthorized: Bool { status == .authorized }

    var canRequestAuthorization: Bool { status == .notDetermined }

    var actionTitle: String {
        isAuthorized ? "刷新 Apple Music 状态" : "连接 Apple Music"
    }

    var compactStatusText: String {
        switch status {
        case .authorized:
            if isWorking { return "正在检查…" }
            switch canPlayCatalog {
            case true: return hasCloudLibrary == false ? "资料库未开启" : "已授权"
            case false: return "需订阅"
            case nil: return "订阅状态未知"
            }
        case .denied: return "访问被拒绝"
        case .restricted: return "访问受限"
        case .notDetermined: return "未授权"
        @unknown default: return "暂不可用"
        }
    }

    var statusText: String {
        switch status {
        case .authorized:
            if isWorking { return "已授权，正在检查订阅…" }
            switch canPlayCatalog {
            case true:
                return hasCloudLibrary == false ? "已授权，可以播放；请在音乐 App 开启同步资料库以同步歌单" : "已授权，可以播放"
            case false: return "已授权，需要有效订阅才能播放"
            case nil: return "已授权，订阅状态暂不可用"
            }
        case .denied: return "访问被拒绝，请在系统设置中允许访问媒体与 Apple Music"
        case .restricted: return "系统限制了 Apple Music 访问"
        case .notDetermined: return "尚未授权"
        @unknown default: return "Apple Music 暂时不可用"
        }
    }
}
