import SwiftUI
import SwiftData

struct CreateLocalPlaylistSheet: View {
    var onCreated: (Playlist) -> Void = { _ in }

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                    .lineLimit(2...4)
            }
            .navigationTitle("新建播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        create()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
#if os(macOS)
        .frame(width: 420, height: 220)
#endif
        .alert("无法创建播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func create() {
        do {
            let playlist = try library.createLocalPlaylist(
                name: name,
                description: descriptionText,
                in: modelContext
            )
            onCreated(playlist)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}

struct EditLocalPlaylistSheet: View {
    let playlist: Playlist

    @Environment(LibraryCollectionStore.self) private var library
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var descriptionText = ""
    @State private var errorMessage = ""
    @State private var isShowingError = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name)
                TextField("描述（可选）", text: $descriptionText, axis: .vertical)
                    .lineLimit(2...4)
            }
            .navigationTitle("编辑播放列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") {
                        save()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task(id: playlist.localID) {
            name = playlist.name
            descriptionText = playlist.descriptionText
        }
#if os(macOS)
        .frame(width: 420, height: 220)
#endif
        .alert("无法编辑播放列表", isPresented: $isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func save() {
        do {
            try library.updateLocalPlaylist(
                playlist,
                name: name,
                description: descriptionText,
                in: modelContext
            )
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }
}
