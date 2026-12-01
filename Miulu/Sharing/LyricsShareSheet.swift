import SwiftUI

struct LyricsShareSession: Identifiable {
    let id = UUID()
    let track: MusicTrackSnapshot
    let lines: [LyricsShareLine]
    let initialLineID: String?

    init(track: Track, document: LyricsDocument, initialLineID: String?) {
        self.track = track.pendingCatalogSnapshotData.flatMap { try? JSONDecoder().decode(MusicTrackSnapshot.self, from: $0) }
            ?? UnifiedRecordingStore.snapshot(track)
        lines = document.shareLines
        self.initialLineID = initialLineID
    }
}

/// Independent of the playback lyrics view: no following, seeking, or karaoke effects.
struct LyricsShareSheet: View {
    let session: LyricsShareSession
    @State private var selection: LyricsShareSelection
    @State private var artwork: CGImage?
    @State private var colors: [Color] = [.indigo, .purple]
    @State private var error: String?
#if os(iOS)
    @State private var destinationRequest: LyricsShareRequest?
#endif
    @State private var showReplacement = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(session: LyricsShareSession) {
        self.session = session
        // Intentional snapshot: later playback updates must not reset a user's selection.
        _selection = State(initialValue: LyricsShareSelection(lines: session.lines, initialLineID: session.initialLineID))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(session.lines) { line in
                            lyricRow(line)
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 12)
                }
                .task {
                    if let id = selection.selectedLines.first?.id { proxy.scrollTo(id, anchor: .center) }
                }
            }
#if os(iOS)
            if selection.canShare {
                LyricsShareDestinations { destination in
                    guard let item = prepareShare(for: destination) else { return }
                    destinationRequest = LyricsShareRequest(item: item, destination: destination)
                }
            }
#else
            ShareLink(item: MusicContentLink.lyrics(session.track, excerpt: selection.text)?.url.absoluteString ?? selection.text) {
                Label("分享歌词", systemImage: "square.and.arrow.up")
            }.disabled(!selection.canShare).padding()
#endif
        }
        .background(.background)
        .presentationDragIndicator(.visible)
#if os(iOS)
        .sheet(item: $destinationRequest) { request in
            LyricsShareDestinationSheet(request: request) { failure in
                destinationRequest = nil
                error = failure
            }
        }
#endif
        .alert("替换之前的所选内容？", isPresented: $showReplacement) {
            Button("取消", role: .cancel) { selection.cancelReplacement() }
            Button("替换", role: .destructive) { selection.replace() }
        } message: {
            Text("此行超出字符数限制，无法添加到之前的所选内容。")
        }
        .alert("无法分享", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
        .task { await loadArtwork() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ArtworkView(seed: session.track.id, url: session.track.artworkReference, targetSize: 64)
                .frame(width: 64, height: 64).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(selection.range == nil ? "未选择行" : "已选择 \(selection.selectedLines.count) 行")
                    .font(.headline)
                Text(selection.range == nil ? "轻点选择一行来分享" : "\(selection.characterCount)/\(LyricsShareText.characterLimit) 个字符")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lyricsShareCount")
            Spacer(minLength: 4)
            Button("关闭", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly).font(.title2)
                .frame(width: 44, height: 44)
                .background(.secondary.opacity(0.16), in: .circle)
                .buttonStyle(.plain)
                .accessibilityIdentifier("lyricsShareClose")
        }
        .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 16)
    }

    private func lyricRow(_ line: LyricsShareLine) -> some View {
        let selected = selection.contains(line.id)
        return Button {
            let result = selection.tap(line.id)
            if case .needsReplacement = result { showReplacement = true }
            if case .lineTooLong = result { error = "此行超过 149 个字符，无法完整分享。请选择其他行。" }
        } label: {
            Text(line.text)
                .font(.title2.bold()).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.65))
                .background {
                    if selected {
                        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay(.black.opacity(0.62))
                            .clipShape(.rect(cornerRadius: 16))
                    } else {
                        RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.13))
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(line.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "重新选择此行；单行时取消选择" : "选择此行或扩展连续范围")
        .accessibilityIdentifier("lyricsShareLine-\(line.id)")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
    }

#if os(iOS)
    private func prepareShare(for destination: LyricsShareDestination) -> MusicShareItem? {
        guard selection.canShare else { return nil }
        let card = LyricsShareCard(title: session.track.title, artist: session.track.artistName,
                                   excerpt: selection.text, artwork: artwork, colors: colors,
                                   presentation: destination == .messages ? .message : .standalone)
        let renderer = ImageRenderer(content: card.frame(width: 360).environment(\.colorScheme, .dark))
        renderer.scale = max(2, displayScale)
        // Messages supplies its own bubble mask and flattens transparent image
        // corners onto white. Give that host an opaque, full-bleed image instead.
        renderer.isOpaque = destination == .messages
        let data = renderer.uiImage?.pngData()
        guard let data else { error = "卡片生成失败，请重试。"; return nil }
        return MusicShareItem(title: session.track.title, text: selection.text,
            url: MusicContentLink.lyrics(session.track, excerpt: selection.text)?.url,
            imageData: data)
    }
#endif

    private func loadArtwork() async {
        guard let reference = session.track.artworkReference else { return }
        if let palette = await ArtworkBackdropPaletteProvider.shared.palette(for: reference), !palette.colors.isEmpty {
            colors = palette.colors.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
        }
        guard !Task.isCancelled, let request = ArtworkImageRequest(reference: reference, targetSize: 160, displayScale: displayScale) else { return }
        if let cached = ArtworkImagePipeline.shared.cachedImage(for: request) { artwork = cached; return }
        do {
            let data: Data
            if let request = PyncmdArtworkRequest(reference: reference) {
                data = try await PyncmdArtworkCache.shared.data(for: request)
            } else if let url = URL(string: reference) {
                data = try await RemoteArtworkCache.shared.data(for: url)
            } else { return }
            artwork = await ArtworkImagePipeline.shared.image(data: data, for: request)
        } catch { /* Artwork is optional; a text card remains shareable offline. */ }
    }
}

/// Renderable without a window: baked artwork diffusion and highlights survive PNG export.
struct LyricsShareCard: View {
    enum Presentation {
        case standalone
        case message

        var cornerRadius: CGFloat { self == .standalone ? 32 : 0 }
    }

    let title: String
    let artist: String
    let excerpt: String
    let artwork: CGImage?
    let colors: [Color]
    var presentation: Presentation = .standalone

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(excerpt).font(.system(size: 23, weight: .bold))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                    Text(artist).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                    HStack(spacing: 4) {
                        Image("MiuluSymbolVector").resizable().scaledToFit().frame(width: 19, height: 15)
                        Text("Miulu").font(.system(size: 13, weight: .medium))
                    }.foregroundStyle(.white.opacity(0.6)).padding(.top, 3)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill").font(.system(size: 16, weight: .semibold))
                    .offset(x: 1).frame(width: 42, height: 42)
                    .background(.white.opacity(0.14), in: .circle)
                    .overlay { Circle().strokeBorder(.white.opacity(0.08), lineWidth: 0.5) }
            }
            .padding(.horizontal, 22).padding(.vertical, 17)
            .background(.black.opacity(0.16))
        }
        .foregroundStyle(.white)
        .background {
            GeometryReader { geometry in
                ZStack {
                    Color.black
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let artwork {
                        Image(decorative: artwork, scale: 1).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .blur(radius: 48).scaleEffect(1.25).opacity(0.8)
                    }
                    LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(colors: [.white.opacity(0.12), .clear], center: .topLeading,
                                   startRadius: 0, endRadius: geometry.size.width * 0.9)
                }
            }
        }
        .clipShape(.rect(cornerRadius: presentation.cornerRadius, style: .continuous))
        .overlay {
            if presentation == .standalone {
                RoundedRectangle(cornerRadius: presentation.cornerRadius, style: .continuous).strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.16), .clear, .white.opacity(0.025)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
            }
        }
    }
}
