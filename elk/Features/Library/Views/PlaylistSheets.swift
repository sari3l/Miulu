import SwiftUI
import SwiftData

struct CreateLocalPlaylistSheet: View {
    var initialTrack: Track? = nil
    var onCreated: (LibraryPlaylistValue) -> Void = { _ in }

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var isSaving = false
    @State private var operation: Task<Void, Never>?
    @FocusState private var isNameFocused: Bool

    var body: some View {
        Group {
#if os(macOS)
            desktopContent
#else
            mobileContent
#endif
        }
        .tint(appTheme.accentText(in: colorScheme))
        .interactiveDismissDisabled(isSaving)
#if os(iOS)
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
#endif
        .onDisappear { operation?.cancel() }
        .onChange(of: ObjectIdentifier(modelContext)) { operation?.cancel() }
        .alert("无法创建歌单", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

#if os(macOS)
    private var desktopContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("创建歌单")
                .font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("名称")
                        .font(.subheadline.weight(.medium))
                    TextField("歌单名称", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($isNameFocused)
                        .accessibilityLabel("名称")
                        .accessibilityIdentifier("playlist-create-name")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("描述（可选）")
                        .font(.subheadline.weight(.medium))
                    TextField("为歌单添加描述", text: $descriptionText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...5)
                        .accessibilityLabel("描述（可选）")
                }

                creationHint
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .controlSize(.large)
            .disabled(isSaving)

            Divider()

            HStack(spacing: 12) {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("取消") {
                    operation?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)

                Button("创建", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
                    .accessibilityIdentifier("playlist-create-save")
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(appTheme.background)
        .defaultFocus($isNameFocused, true)
    }
#else
    private var mobileContent: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .accessibilityIdentifier("playlist-create-name")
                    TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                        .lineLimit(2...4)
                } footer: {
                    creationHint
                }
                .disabled(isSaving)
            }
            .scrollContentBackground(appTheme == .northern ? .hidden : .visible)
            .background(appTheme.background)
            .navigationTitle("创建歌单")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        operation?.cancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        create()
                    }
                    .disabled(!canCreate)
                    .accessibilityIdentifier("playlist-create-save")
                }
            }
        }
    }
#endif

    private var canCreate: Bool {
        !isSaving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var creationHint: Text {
        if let initialTrack {
            Text("创建后将“\(initialTrack.name)”加入歌单。")
        } else {
            Text("Miulu 歌单可收录不同音源的歌曲。")
        }
    }

    private func create() {
        guard canCreate else { return }
        let requestedName = name, requestedDescription = descriptionText
        isSaving = true
        operation = Task { @MainActor in
            defer { isSaving = false }
            do {
                let playlist = try await library.createLocalPlaylist(
                    name: requestedName, description: requestedDescription,
                    initialTrack: initialTrack, in: modelContext
                )
                try Task.checkCancellation()
                onCreated(playlist)
                dismiss()
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isShowingError = true
            }
        }
    }

}

struct EditLocalPlaylistSheet: View {
    let playlist: LibraryPlaylistValue
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @State private var hasLoadedDraft = false
    private var currentTarget: LibraryPlaylistValue? {
        libraryRead.resolve(.playlist, id: playlist.localID).flatMap { libraryRead.playlistsByID[$0] }
    }

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false
    @State private var isSaving = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if currentTarget == nil {
                    Text("此播放列表已删除。你的编辑内容仍保留，但无法存储到原播放列表。")
                        .foregroundStyle(.secondary)
                }
                TextField("名称", text: $name)
                TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                    .lineLimit(2...4)
            }
            .navigationTitle("编辑播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        operation?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") {
                        save()
                    }
                    .disabled(isSaving || currentTarget == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task {
            guard !hasLoadedDraft else { return }
            hasLoadedDraft = true
            name = playlist.name
            descriptionText = playlist.descriptionText
        }
#if os(macOS)
        .frame(width: 420, height: 220)
#endif
        .onDisappear { operation?.cancel() }
        .onChange(of: ObjectIdentifier(modelContext)) { operation?.cancel() }
        .onChange(of: playlist.localID) { operation?.cancel() }
        .alert("无法编辑播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func save() {
        guard !isSaving, let target = currentTarget else { return }
        let requestedName = name, requestedDescription = descriptionText
        isSaving = true
        operation = Task { @MainActor in
            defer { isSaving = false }
            do {
                try await library.updateLocalPlaylist(
                    target, name: requestedName, description: requestedDescription, in: modelContext
                )
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isShowingError = true
            }
        }
    }
}
