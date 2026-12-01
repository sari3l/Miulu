import SwiftUI

struct MusicAccountLogoutMenu: View {
    let source: CatalogSource
    @Environment(MusicAccountStore.self) private var accounts
    @State private var isWorking = false
    @State private var confirmsAllDevices = false
    @State private var errorMessage: String?

    var body: some View {
        Menu {
            Button("仅退出此设备", role: .destructive) {
                logout(.thisDevice)
            }
            Button("退出所有 Miulu 设备", role: .destructive) {
                confirmsAllDevices = true
            }
        } label: {
            Label(isWorking ? "正在退出…" : "退出", systemImage: "rectangle.portrait.and.arrow.right")
        }
        .disabled(isWorking)
        .accessibilityLabel("退出\(source.displayName)账号")
        .confirmationDialog("退出所有 Miulu 设备？", isPresented: $confirmsAllDevices, titleVisibility: .visible) {
            Button("退出所有 Miulu 设备", role: .destructive) { logout(.allDevices) }
        } message: {
            Text("使用同一 iCloud 钥匙串的 Miulu 会在同步后退出这个音乐账号，离线设备需联网后生效。")
        }
        .alert("未能退出账号", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func logout(_ scope: MusicAccountLogoutScope) {
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await accounts.logout(source, scope: scope)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
