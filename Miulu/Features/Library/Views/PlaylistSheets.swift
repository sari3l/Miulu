import SwiftUI
import SwiftData
#if os(iOS)
import PhotosUI
#endif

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
#if os(iOS)
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var coverData: Data?
    @State private var isLoadingCover = false
#endif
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
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .task(id: selectedPhoto) { await loadCover() }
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
#if os(iOS)
                Section {
                    VStack(spacing: 14) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            ZStack(alignment: .bottomTrailing) {
                                if let coverData, let image = UIImage(data: coverData) {
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: 200, height: 200).clipped()
                                } else {
                                    ArtworkView(seed: name, targetSize: 200)
                                        .frame(width: 200, height: 200)
                                }
                                Image(systemName: "photo.badge.plus")
                                    .font(.title2).padding(12)
                                    .foregroundStyle(.white).background(.tint, in: .circle)
                                    .padding(12)
                            }
                            .clipShape(.rect(cornerRadius: 12))
                            .overlay { if isLoadingCover { ProgressView() } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("选择歌单封面")
                        .accessibilityIdentifier("playlist-create-cover")
                        if coverData != nil {
                            Button("移除自定义封面") { selectedPhoto = nil; coverData = nil }
                                .font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                .listRowBackground(Color.clear)
                .disabled(isSaving)
#endif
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
        let valid = !isSaving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
#if os(iOS)
        return valid && !isLoadingCover
#else
        return valid
#endif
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
            var coverReference: String?
            do {
#if os(iOS)
                if let coverData { coverReference = try await LocalPlaylistArtworkStore.shared.save(coverData) }
#endif
                let playlist = try await library.createLocalPlaylist(
                    name: requestedName, description: requestedDescription,
                    initialTrack: initialTrack, artworkReference: coverReference, in: modelContext
                )
                coverReference = nil // The committed playlist now owns this file.
                try Task.checkCancellation()
                onCreated(playlist)
                dismiss()
            } catch {
                if let coverReference, !(error is LibraryCommittedWriteError) {
                    await LocalPlaylistArtworkStore.shared.remove(coverReference)
                }
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isShowingError = true
            }
        }
    }

#if os(iOS)
    private func loadCover() async {
        guard let selectedPhoto else { isLoadingCover = false; return }
        isLoadingCover = true
        do {
            guard let data = try await selectedPhoto.loadTransferable(type: Data.self) else {
                throw LocalPlaylistArtworkStore.CoverError.invalidImage
            }
            let prepared = try await LocalPlaylistArtworkStore.shared.prepare(data)
            try Task.checkCancellation()
            coverData = prepared
            isLoadingCover = false
        } catch {
            guard !Task.isCancelled else { return }
            isLoadingCover = false
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
#endif

}

struct EditLocalPlaylistSheet: View {
    let playlist: LibraryPlaylistValue
    @LibraryRead private var libraryRead: LibraryReadSnapshot
    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var appTheme
    @Environment(\.systemAppColorScheme) private var systemColorScheme
    @State private var loaded = false
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var entries: [LibraryEntryValue] = []
    @State private var originalIDs: [UUID] = []
    @State private var selectedIDs = Set<UUID>()
    @State private var updatesArtwork = false
    @State private var saving = false
    @State private var error: String?
#if os(iOS)
    @State private var photo: PhotosPickerItem?
    @State private var coverData: Data?
    @State private var loadingCover = false
#endif

    var body: some View {
        NavigationStack {
            Form {
#if os(iOS)
                Section {
                    VStack(spacing: 12) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            ZStack(alignment: .bottomTrailing) {
                                if let coverData, let image = UIImage(data: coverData) {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 160, height: 160).clipped()
                                } else {
                                    ArtworkView(seed: playlist.name, url: updatesArtwork ? entries.first?.resolvedArtworkURL(in: libraryRead) : playlist.resolvedArtworkURL, targetSize: 160)
                                        .frame(width: 160, height: 160)
                                }
                                Image(systemName: "photo").padding(10).foregroundStyle(.white).background(.tint, in: .circle).padding(8)
                            }.clipShape(.rect(cornerRadius: 10))
                        }.buttonStyle(.plain).accessibilityLabel("更换歌单封面")
                        if coverData != nil || !updatesArtwork && playlist.pictureID != nil {
                            Button("移除自定义封面") { photo = nil; coverData = nil; updatesArtwork = true }
                        }
                        if loadingCover { ProgressView("正在读取图片…") }
                    }.frame(maxWidth: .infinity).padding(.vertical, 12)
                }
#endif
                Section {
                    TextField("名称", text: $name)
                    TextField("描述（可选）", text: $descriptionText, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    ForEach(entries) { entry in
                        if let track = entry.resolvedTrack(in: libraryRead) {
                            Button {
                                if !selectedIDs.insert(entry.localID).inserted { selectedIDs.remove(entry.localID) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selectedIDs.contains(entry.localID) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedIDs.contains(entry.localID) ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.name).foregroundStyle(.primary).lineLimit(1)
                                        Text(track.artistName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                    .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        selectedIDs.subtract(offsets.map { entries[$0].localID })
                        entries.remove(atOffsets: offsets)
                    }
                    if !selectedIDs.isEmpty {
                        Button("移除所选歌曲（\(selectedIDs.count)）", role: .destructive) {
                            entries.removeAll { selectedIDs.contains($0.localID) }; selectedIDs = []
                        }
                    }
                } header: { Text("歌曲 · \(entries.count)") } footer: { Text("拖动右侧手柄调整顺序，点选歌曲可批量移除。存储后生效。") }
            }
            .disabled(saving)
#if os(iOS)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
#endif
            .navigationTitle("编辑播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: "xmark") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("存储", systemImage: "checkmark", action: save).disabled(!canSave) }
            }
        }
        .environment(\.colorScheme, appTheme == .northern ? .dark : systemColorScheme ?? .light)
        .preferredColorScheme(appTheme == .northern ? .dark : systemColorScheme)
        .tint(appTheme.accentText(in: appTheme == .northern ? .dark : systemColorScheme ?? .light))
        .interactiveDismissDisabled(saving)
        .task {
            guard !loaded else { return }; loaded = true
            name = playlist.name; descriptionText = playlist.descriptionText
            entries = playlist.orderedEntries(in: libraryRead); originalIDs = entries.map(\.localID)
        }
#if os(iOS)
        .task(id: photo) {
            guard let photo else { loadingCover = false; return }
            loadingCover = true
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw LocalPlaylistArtworkStore.CoverError.invalidImage }
                let prepared = try await LocalPlaylistArtworkStore.shared.prepare(data)
                try Task.checkCancellation()
                coverData = prepared; updatesArtwork = true; loadingCover = false
            } catch {
                guard !Task.isCancelled else { return }; loadingCover = false; self.error = error.localizedDescription
            }
        }
#else
        .frame(minWidth: 440, minHeight: 520)
#endif
        .alert("无法编辑播放列表", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
    private var canSave: Bool {
        let valid = loaded && !saving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && libraryRead.playlistsByID[playlist.localID] != nil
#if os(iOS)
        return valid && !loadingCover
#else
        return valid
#endif
    }
    private func save() {
        guard canSave else { return }; saving = true
        let orderedIDs = entries.map(\.localID), requestedName = name, requestedDescription = descriptionText
        Task { @MainActor in
            defer { saving = false }
            var reference: String?
            do {
#if os(iOS)
                if let coverData { reference = try await LocalPlaylistArtworkStore.shared.save(coverData) }
#endif
                try await library.editLocalPlaylist(playlist, name: requestedName, description: requestedDescription,
                    artworkReference: reference, updatesArtwork: updatesArtwork,
                    originalEntryIDs: originalIDs, orderedEntryIDs: orderedIDs, in: context)
#if os(iOS)
                if updatesArtwork, let old = playlist.pictureID, old != reference { await LocalPlaylistArtworkStore.shared.remove(old) }
#endif
                dismiss()
            } catch {
#if os(iOS)
                if let reference, !(error is LibraryCommittedWriteError) { await LocalPlaylistArtworkStore.shared.remove(reference) }
#endif
                self.error = error.localizedDescription
            }
        }
    }
}
