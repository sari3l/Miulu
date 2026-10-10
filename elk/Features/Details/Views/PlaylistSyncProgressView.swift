import SwiftUI

/// Progress observation stays below the playlist's expensive row projection.
/// This view presents an existing store-owned operation; it never owns its task.
struct PlaylistSyncProgressEntry: View {
    let playlistID: UUID
    @Environment(LibraryCollectionStore.self) private var library

    var body: some View {
        if let activity = library.playlistSyncProgress.activities[playlistID] {
            PlaylistSyncProgressButton(activity: activity)
                .id(activity.id)
        }
    }
}

private struct PlaylistSyncProgressButton: View {
    let activity: PlaylistSyncActivity
    @State private var presentedActivity: PlaylistSyncActivity?

    var body: some View {
        Button {
            // Opening manually also consumes the first-import presentation.
            activity.markPresented()
            presentedActivity = activity
        } label: {
            HStack(spacing: 12) {
                if activity.isRunning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: activity.progressSymbol)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(activity.progressTitle)
                        .font(.subheadline)
                    Text(activity.isRunning ? "查看同步进度" : "查看同步结果")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playlist-sync-progress")
        .sheet(item: $presentedActivity) { activity in
            PlaylistSyncProgressSheet(activity: activity)
        }
        .task(id: activity.canPresentAutomatically) {
            guard activity.canPresentAutomatically else { return }
            // Fast imports finish without briefly flashing a sheet. Leaving
            // the page cancels only this presentation delay, never the import.
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            guard !Task.isCancelled, activity.claimAutomaticPresentation() else { return }
            presentedActivity = activity
        }
    }
}

struct PlaylistSyncProgressSheet: View {
    let activity: PlaylistSyncActivity
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(MusicDisplayText.simplified(activity.title))
                            .font(.title2.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let total = activity.estimatedTotal {
                            Text("\(total.formatted()) 首歌曲")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Label(activity.progressTitle, systemImage: activity.progressSymbol)
                            .font(.headline)
                        if activity.isRunning {
                            stepProgress
                        }
                        Text(activity.progressExplanation)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button(activity.isRunning ? "收起，继续同步" : "完成") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("playlist-sync-dismiss")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("歌单同步")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(activity.isRunning ? "收起" : "关闭") { dismiss() }
                }
            }
        }
#if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
#elseif os(macOS)
        .frame(minWidth: 360, idealWidth: 420, minHeight: 340)
#endif
    }

    @ViewBuilder
    private var stepProgress: some View {
        let progress = activity.progress
        if let total = progress.total, total > 0,
           progress.phase == .organizingTracks || progress.phase == .preparingEntries {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(progress.completed), total: Double(total))
                Text(progress.phase == .organizingTracks
                     ? "已整理 \(progress.completed.formatted()) / \(total.formatted()) 首"
                     : "当前步骤已处理 \(progress.completed.formatted()) / \(total.formatted()) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            ProgressView()
                .accessibilityLabel(activity.progressTitle)
        }
    }
}

private extension PlaylistSyncActivity {
    var progressTitle: String {
        switch status {
        case .completed: "同步完成"
        case .cancelled: "同步已停止"
        case .failed: "同步未完成"
        case .running:
            switch progress.phase {
            case .waiting: "等待同步"
            case .fetching: "正在获取歌曲"
            case .validating: "正在准备同步"
            case .organizingTracks: "正在整理歌曲"
            case .preparingEntries: "正在更新歌单"
            case .saving: "正在保存歌单"
            }
        }
    }

    var progressSymbol: String {
        switch status {
        case .running: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "pause.circle"
        case .failed: "exclamationmark.circle"
        }
    }

    var progressExplanation: String {
        switch status {
        case .running:
            "可以收起此窗口继续浏览，同步会在 App 内继续。"
        case .completed:
            "歌单已更新。"
        case .cancelled:
            "同步已停止。回到歌单后可以重新刷新。"
        case .failed:
            "暂时无法完成同步。已保存的歌单仍可使用，请稍后重新刷新。"
        }
    }
}
