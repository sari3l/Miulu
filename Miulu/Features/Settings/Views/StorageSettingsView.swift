import Observation
import SwiftUI

struct StorageSettingsView: View {
    @Environment(\.appTheme) private var appTheme
    @State private var model = StorageSettingsModel()

    var body: some View {
        @Bindable var model = model

        Group {
#if os(iOS)
        Form {
            Section {
                LabeledContent("封面与临时文件") {
                    if model.isCalculatingSize {
                        ProgressView()
                    } else {
                        Text(model.formattedCacheSize)
                            .monospacedDigit()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("缓存容量")
                .accessibilityValue(model.cacheSizeAccessibilityValue)

                Button(role: .destructive) {
                    model.clearCache()
                } label: {
                    HStack {
                        Text(model.isClearing ? "正在清理…" : "清理缓存")
                        Spacer()
                        if model.isClearing { ProgressView() }
                    }
                }
                .foregroundStyle(.red)
                .disabled(!model.canClearCache)
                .accessibilityIdentifier("settings-clear-cache")
            } header: {
                Text("缓存")
            } footer: {
                Text("清理可重新下载的封面与临时文件，不影响账号、资料库、收藏和设置。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
        .background(appTheme.background)
        .navigationBarTitleDisplayMode(.inline)
#else
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("缓存")
                    .font(.headline)

                CacheStorageSection(model: model)
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
#if os(macOS)
        .frame(minWidth: 390, idealWidth: 415, minHeight: 430)
#endif
#endif
        }
        .task {
            model.refreshCacheSize()
        }
        .onDisappear {
            model.cancelOperations()
        }
        .alert(model.errorTitle, isPresented: $model.isShowingError) {
            Button("重新计算") {
                model.refreshCacheSize()
            }
            Button("好", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
        }
    }
}

private struct CacheStorageSection: View {
    let model: StorageSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text("封面与临时文件")
                    .font(.headline)

                Spacer(minLength: 12)

                if model.isCalculatingSize {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else {
                    Text(model.formattedCacheSize)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("缓存容量")
            .accessibilityValue(model.cacheSizeAccessibilityValue)

            Text("缓存仅包含可重新下载的封面等临时文件。清理不会影响账号、资料库、收藏或应用设置。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Spacer(minLength: 0)

                Button(role: .destructive) {
                    model.clearCache()
                } label: {
                    HStack(spacing: 7) {
                        if model.isClearing {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                        }

                        Text(model.isClearing ? "正在清理…" : "清理缓存")
                    }
                    .frame(minWidth: 82)
                }
                .disabled(!model.canClearCache)
                .accessibilityLabel(model.isClearing ? "正在清理缓存" : "清理缓存")
                .accessibilityHint("删除可重新下载的封面等临时文件")
            }
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        }
    }
}

@Observable
@MainActor
private final class StorageSettingsModel {
    private enum Operation: Equatable {
        case idle
        case calculatingSize
        case clearing
    }

    private(set) var cacheSize: Int64?
    private var operation: Operation = .idle
    var errorTitle = "存储操作失败"
    var errorMessage = ""
    var isShowingError = false

    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var operationGeneration = 0

    var isCalculatingSize: Bool { operation == .calculatingSize }
    var isClearing: Bool { operation == .clearing }

    var canClearCache: Bool {
        operation == .idle && (cacheSize ?? 0) > 0
    }

    var formattedCacheSize: String {
        guard let cacheSize else { return "暂不可用" }
        return Self.format(byteCount: cacheSize)
    }

    var cacheSizeAccessibilityValue: String {
        isCalculatingSize ? "正在计算" : formattedCacheSize
    }

    func refreshCacheSize() {
        guard operation == .idle else { return }
        start(.calculatingSize)
    }

    func clearCache() {
        guard canClearCache else { return }
        start(.clearing)
    }

    func cancelOperations() {
        operationGeneration &+= 1
        // This only stops updates to the departing page. A clear that already
        // entered MiuluCacheStorage is process-owned and continues to completion.
        operationTask?.cancel()
        operationTask = nil
        operation = .idle
    }

    private func start(_ newOperation: Operation) {
        operationTask?.cancel()
        operationGeneration &+= 1
        let generation = operationGeneration

        operation = newOperation
        isShowingError = false

        operationTask = Task { [weak self] in
            guard let self else { return }

            switch newOperation {
            case .calculatingSize:
                await calculateCacheSize(generation: generation)
            case .clearing:
                await clearCache(generation: generation)
            case .idle:
                break
            }

            guard isCurrent(generation) else { return }
            operation = .idle
            operationTask = nil
        }
    }

    private func calculateCacheSize(generation: Int) async {
        do {
            let size = try await MiuluCacheStorage.size()
            try Task.checkCancellation()
            guard isCurrent(generation) else { return }
            cacheSize = max(0, size)
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(generation) else { return }
            presentError(
                title: "无法计算缓存大小",
                error: error
            )
        }
    }

    private func clearCache(generation: Int) async {
        do {
            try await MiuluCacheStorage.clear()
            try Task.checkCancellation()
        } catch is CancellationError {
            return
        } catch {
            await refreshAfterFailedClear(generation: generation)
            guard isCurrent(generation) else { return }
            presentError(title: "无法清理缓存", error: error)
            return
        }

        do {
            let size = try await MiuluCacheStorage.size()
            try Task.checkCancellation()
            guard isCurrent(generation) else { return }
            cacheSize = max(0, size)
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(generation) else { return }
            cacheSize = nil
            presentError(
                title: "缓存已清理",
                message: "缓存已清理，但暂时无法刷新容量。请重新计算。"
            )
        }
    }

    private func refreshAfterFailedClear(generation: Int) async {
        guard let size = try? await MiuluCacheStorage.size(),
              !Task.isCancelled,
              isCurrent(generation)
        else { return }

        cacheSize = max(0, size)
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && operationGeneration == generation
    }

    private func presentError(title: String, error: Error) {
        presentError(
            title: title,
            message: "请稍后重试。\n\n\(error.localizedDescription)"
        )
    }

    private func presentError(title: String, message: String) {
        errorTitle = title
        errorMessage = message
        isShowingError = true
    }

    private static func format(byteCount: Int64) -> String {
        guard byteCount > 0 else { return "0 B" }

        return ByteCountFormatter.string(
            fromByteCount: byteCount,
            countStyle: .file
        )
    }
}
