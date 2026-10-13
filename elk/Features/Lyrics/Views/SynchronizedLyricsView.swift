import SwiftUI

enum LyricsPresentation {
    case inspector
    case nowPlaying

    var lineSpacing: CGFloat {
        switch self {
        case .inspector: 18
        case .nowPlaying: 52
        }
    }

    var originalFont: Font {
        switch self {
        case .inspector: .title3
        case .nowPlaying: .system(size: 30)
        }
    }

    var translatedFont: Font {
        switch self {
        case .inspector: .subheadline
        case .nowPlaying: .title3
        }
    }

    var plainOriginalFont: Font {
        switch self {
        case .inspector: .title3.weight(.medium)
        case .nowPlaying: .system(size: 30, weight: .semibold)
        }
    }

    var plainTranslatedFont: Font {
        switch self {
        case .inspector: .body
        case .nowPlaying: .title3
        }
    }
}

struct SynchronizedLyricsView: View {
    @Environment(PlayerController.self) private var player
    let presentation: LyricsPresentation

    init(presentation: LyricsPresentation = .inspector) {
        self.presentation = presentation
    }

    var body: some View {
        Group {
            switch player.lyricsState {
            case .idle:
                LyricsStatusView(
                    systemName: "quote.bubble",
                    title: "播放歌曲后在这里查看歌词"
                )
            case .loading:
                LyricsLoadingView()
            case .loaded:
                if let document = player.lyricsDocument {
                    LyricsDocumentView(
                        document: document,
                        activeLineID: player.activeLyricsLineID,
                        presentation: presentation
                    )
                } else {
                    LyricsStatusView(
                        systemName: "quote.bubble",
                        title: "暂无歌词"
                    )
                }
            case .unavailable:
                LyricsStatusView(
                    systemName: "quote.bubble",
                    title: player.currentTrack?.source == .appleMusic ? "Apple Music 歌词暂不可用" : "暂无歌词",
                    message: player.currentTrack?.source == .appleMusic
                        ? "暂未找到这首歌曲的匹配歌词"
                        : "这首歌曲暂时没有可用歌词"
                )
            case .error(let message):
                LyricsStatusView(
                    systemName: "exclamationmark.triangle",
                    title: "歌词加载失败",
                    message: message
                )
            }
        }
        .id(player.currentTrack?.localID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LyricsDocumentView: View {
    let document: LyricsDocument
    let activeLineID: LyricsLine.ID?
    let presentation: LyricsPresentation

    var body: some View {
        if !document.lines.isEmpty {
            TimedLyricsView(
                lines: document.lines,
                activeLineID: activeLineID,
                presentation: presentation
            )
        } else if let plainText = document.plainText, !plainText.isEmpty {
            PlainLyricsView(
                original: plainText,
                translated: document.translatedPlainText,
                presentation: presentation
            )
        } else {
            LyricsStatusView(
                systemName: "quote.bubble",
                title: "暂无歌词",
                message: "这首歌曲暂时没有可用歌词"
            )
        }
    }
}

private struct TimedLyricsView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var nowPlayingScrollPosition: ScrollPosition
    @State private var rowMotion = LyricsRowMotion()
    @State private var rowMotionTargetID: LyricsLine.ID?
    @State private var rowMeasurements = LyricsRowMeasurements()
    @State private var isCatchingUpScroll = false
    @State private var catchUpTrigger = 0
    @State private var scrollFollow = LyricsScrollFollowState()
#if os(iOS)
    @State private var scrollWave = LyricsScrollWave()
#endif

    let lines: [LyricsLine]
    let activeLineID: LyricsLine.ID?
    let presentation: LyricsPresentation

    init(lines: [LyricsLine], activeLineID: LyricsLine.ID?, presentation: LyricsPresentation) {
        self.lines = lines
        self.activeLineID = activeLineID
        self.presentation = presentation
        // Let the first layout begin with its target. Reopening mid-song does
        // not need an empty position followed by another onAppear mutation.
        _nowPlayingScrollPosition = State(initialValue: activeLineID.map {
            ScrollPosition(id: $0, anchor: LyricsScrollBehavior.nowPlayingAnchor)
        } ?? ScrollPosition(idType: LyricsLine.ID.self))
    }

    var body: some View {
        let activeIndex = activeLineID.flatMap { activeID in
            lines.firstIndex { $0.id == activeID }
        }

        GeometryReader { geometry in
            switch presentation {
            case .inspector:
                inspectorLyrics(in: geometry, activeIndex: activeIndex)
            case .nowPlaying:
                nowPlayingLyrics(
                    in: geometry,
                    activeIndex: activeIndex ?? lines.indices.first
                )
            }
        }
        .onChange(of: lines) { _, lines in
            rowMeasurements.retain(lineIDs: Set(lines.map(\.id)))
        }
    }

    private func nowPlayingLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        let lineSpacing = max(
            presentation.lineSpacing,
            min(96, geometry.size.height / 6.4 - 30)
        )
        let layoutContext = measurementContext(width: geometry.size.width)

        return ScrollView(.vertical, showsIndicators: false) {
            lyricsStack(
                activeIndex: activeIndex,
                spacing: lineSpacing,
                layoutContext: layoutContext,
                nowPlayingViewportHeight: geometry.size.height,
                onSeek: { line in
                    seek(to: line) {
                        scrollNowPlaying(to: line.id)
                    }
                }
            )
                .scrollTargetLayout()
#if os(iOS)
                .padding(.horizontal, 4)
#else
                .padding(.horizontal, 24)
#endif
                .padding(.top, max(84, geometry.size.height * 0.30))
                .padding(.bottom, max(32, geometry.size.height * 0.70))
        }
        .scrollPosition(
            $nowPlayingScrollPosition,
            anchor: LyricsScrollBehavior.nowPlayingAnchor
        )
#if os(iOS)
        .scrollClipDisabled()
        .mask {
            IOSLyricsViewportMask()
                // Allow the blurred glyphs to extend beyond the text column.
                .padding(.horizontal, -24)
        }
#else
        .mask {
            NowPlayingLyricsTopFadeMask(
                viewportHeight: geometry.size.height
            )
        }
#endif
        .onChange(of: activeLineID) { oldID, newID in
            guard newID != oldID, let newID else { return }
            positionNowPlaying(
                from: oldID,
                to: newID,
                spacing: lineSpacing,
                layoutContext: layoutContext,
                viewportHeight: geometry.size.height
            )
        }
        .onScrollPhaseChange { oldPhase, newPhase in
            if handleScrollPhase(from: oldPhase, to: newPhase),
               let latestID = player.activeLyricsLineID {
                scrollNowPlaying(to: latestID)
            }
        }
#if !os(iOS)
        .task(id: rowMotion.trigger) {
            await completeNowPlayingRowMotion()
        }
        .task(id: catchUpTrigger) {
            await completeCatchUpScroll()
        }
#endif
        .task(id: scrollFollow.resumeTrigger) {
            await resumeNowPlayingAfterManualBrowse()
        }
    }

    private func inspectorLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        let layoutContext = measurementContext(width: geometry.size.width)
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: presentation.lineSpacing) {
                    Color.clear
                        .frame(height: 6)
                        .id(LyricsScrollMarker.top)
                        .accessibilityHidden(true)

                    lyricsRows(activeIndex: activeIndex, layoutContext: layoutContext) { line in
                        seek(to: line) {
                            scrollInspector(to: line.id, using: proxy, animated: true)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, max(32, geometry.size.height * 0.64))
            }
            .onAppear {
                scrollInspector(to: activeLineID, using: proxy, animated: false)
            }
            .onChange(of: activeLineID) { oldID, newID in
                guard newID != oldID else { return }
                positionInspector(
                    from: oldID,
                    to: newID,
                    using: proxy,
                    layoutContext: layoutContext,
                    viewportHeight: geometry.size.height
                )
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                if handleScrollPhase(from: oldPhase, to: newPhase) {
                    scrollInspector(to: player.activeLyricsLineID, using: proxy, animated: true)
                }
            }
            .task(id: rowMotion.trigger) {
                await completeInspectorRowMotion(using: proxy)
            }
            .task(id: catchUpTrigger) {
                await completeCatchUpScroll()
            }
            .task(id: scrollFollow.resumeTrigger) {
                await resumeInspectorAfterManualBrowse(using: proxy)
            }
        }
    }

    private func positionNowPlaying(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID,
        spacing: CGFloat,
        layoutContext: LyricsRowLayoutContext,
        viewportHeight: CGFloat
    ) {
        guard !scrollFollow.isManuallyBrowsing else { return }
#if os(iOS)
        if let motion = makeRowMotion(
            from: oldID,
            to: newID,
            spacing: spacing,
            anchor: LyricsScrollBehavior.nowPlayingAnchor,
            layoutContext: layoutContext,
            viewportHeight: viewportHeight,
            requiresScrollableInspectorLines: false
        ), let oldIndex = motion.oldIndex, let newIndex = motion.newIndex {
            scrollWave.advance(travel: motion.travel, from: oldIndex, to: newIndex)
        } else {
            resetScrollWave()
        }
        // Move the actual viewport from the first frame, keeping lazy row
        // realization and position-based effects in step with the text.
        scrollNowPlaying(to: newID)
#else
        if rowMotion.isActive {
            // Fast consecutive lines and seeks must not wait for an older wave.
            cancelRowMotion()
            scrollNowPlaying(to: newID)
            return
        }
        if isCatchingUpScroll {
            scrollNowPlaying(to: newID)
            return
        }

        guard let motion = makeRowMotion(
            from: oldID,
            to: newID,
            spacing: spacing,
            anchor: LyricsScrollBehavior.nowPlayingAnchor,
            layoutContext: layoutContext,
            viewportHeight: viewportHeight,
            requiresScrollableInspectorLines: false
        ) else {
            scrollNowPlaying(to: newID)
            return
        }

        rowMotionTargetID = newID
        rowMotion = motion
#endif
    }

    private func positionInspector(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID?,
        using proxy: ScrollViewProxy,
        layoutContext: LyricsRowLayoutContext,
        viewportHeight: CGFloat
    ) {
        guard !scrollFollow.isManuallyBrowsing else { return }
        guard !rowMotion.isActive else { return }
        if isCatchingUpScroll {
            catchUpTrigger &+= 1
            scrollInspector(to: newID, using: proxy, animated: true)
            return
        }

        guard let motion = makeRowMotion(
            from: oldID,
            to: newID,
            spacing: presentation.lineSpacing,
            anchor: LyricsScrollBehavior.inspectorAnchor,
            layoutContext: layoutContext,
            viewportHeight: viewportHeight,
            requiresScrollableInspectorLines: true
        ) else {
            beginCatchUpScroll()
            scrollInspector(to: newID, using: proxy, animated: true)
            return
        }

        rowMotionTargetID = newID
        rowMotion = motion
    }

    @MainActor
    private func completeNowPlayingRowMotion() async {
        let motion = rowMotion
        guard motion.isActive,
              let targetID = rowMotionTargetID else { return }

        do {
            try await Task.sleep(
                nanoseconds: UInt64(motion.totalDuration * 1_000_000_000)
            )
        } catch {
            return
        }

        guard !Task.isCancelled,
              rowMotion.trigger == motion.trigger,
              rowMotion.isActive,
              !scrollFollow.isManuallyBrowsing else { return }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rowMotion.isActive = false
            rowMotionTargetID = nil
            nowPlayingScrollPosition.scrollTo(id: targetID)
        }

        guard let latestID = player.activeLyricsLineID,
              latestID != targetID else { return }
        scrollNowPlaying(to: latestID)
    }

    @MainActor
    private func completeInspectorRowMotion(using proxy: ScrollViewProxy) async {
        let motion = rowMotion
        guard motion.isActive,
              let targetID = rowMotionTargetID else { return }

        do {
            try await Task.sleep(
                nanoseconds: UInt64(motion.totalDuration * 1_000_000_000)
            )
        } catch {
            return
        }

        guard !Task.isCancelled,
              rowMotion.trigger == motion.trigger,
              rowMotion.isActive,
              !scrollFollow.isManuallyBrowsing else { return }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rowMotion.isActive = false
            rowMotionTargetID = nil
            scrollInspector(to: targetID, using: proxy, animated: false)
        }

        let latestID = player.activeLyricsLineID
        guard latestID != targetID else { return }
        beginCatchUpScroll()
        scrollInspector(to: latestID, using: proxy, animated: true)
    }

    private func beginCatchUpScroll() {
#if os(iOS)
        guard presentation != .nowPlaying else { return }
#endif
        isCatchingUpScroll = true
        catchUpTrigger &+= 1
    }

    @MainActor
    private func completeCatchUpScroll() async {
        let trigger = catchUpTrigger
        guard isCatchingUpScroll else { return }

        do {
            try await Task.sleep(
                nanoseconds: UInt64(
                    (presentation == .nowPlaying
                        ? LyricsScrollBehavior.nowPlayingScrollDuration
                        : LyricsScrollBehavior.scrollAnimationDuration)
                        * 1_000_000_000
                )
            )
        } catch {
            return
        }

        guard !Task.isCancelled,
              catchUpTrigger == trigger else { return }
        isCatchingUpScroll = false
    }

    private func cancelRowMotion() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
#if os(iOS)
            scrollWave = LyricsScrollWave()
#endif
            // Invalidate the completion task before a seek can choose a new target.
            rowMotion.trigger &+= 1
            rowMotion.isActive = false
            rowMotionTargetID = nil
            isCatchingUpScroll = false
            catchUpTrigger &+= 1
        }
    }

    private func handleScrollPhase(from oldPhase: ScrollPhase, to phase: ScrollPhase) -> Bool {
        switch scrollFollow.scrollPhaseChanged(from: oldPhase, to: phase) {
        case .none:
            return false
        case .suspend:
            cancelRowMotion()
            return false
        case .resumeImmediately:
            cancelRowMotion()
            beginCatchUpScroll()
            return true
        }
    }

    private func scrollNowPlaying(to lineID: LyricsLine.ID) {
#if !os(iOS)
        beginCatchUpScroll()
#endif
        withAnimation(reduceMotion ? nil : LyricsScrollBehavior.nowPlayingScrollAnimation) {
            nowPlayingScrollPosition.scrollTo(id: lineID)
        }
    }

#if os(iOS)
    private func resetScrollWave() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollWave = LyricsScrollWave()
        }
    }
#endif

    private func seek(to line: LyricsLine, scroll: () -> Void) {
        guard player.canSeek else { return }
        scrollFollow.resumeAutomatically()
        cancelRowMotion()
        beginCatchUpScroll()
        player.seek(line.startTime)
        // Recenter even when tapping the current line: its ID did not change.
        scroll()
    }

    @MainActor
    private func resumeNowPlayingAfterManualBrowse() async {
        guard await waitForManualBrowseResume() else { return }
        // The view's activeLineID is a snapshot from before the suspension.
        // Read the live player so resuming goes straight to the current line.
        guard let latestID = player.activeLyricsLineID else { return }
        scrollNowPlaying(to: latestID)
    }

    @MainActor
    private func resumeInspectorAfterManualBrowse(using proxy: ScrollViewProxy) async {
        guard await waitForManualBrowseResume() else { return }
        guard let latestID = player.activeLyricsLineID else { return }
        beginCatchUpScroll()
        scrollInspector(to: latestID, using: proxy, animated: true)
    }

    @MainActor
    private func waitForManualBrowseResume() async -> Bool {
        let trigger = scrollFollow.resumeTrigger
        guard scrollFollow.isManuallyBrowsing else { return false }

        do {
            try await Task.sleep(
                nanoseconds: UInt64(
                    LyricsScrollBehavior.manualBrowseResumeDelay * 1_000_000_000
                )
            )
        } catch {
            return false
        }

        guard !Task.isCancelled,
              scrollFollow.canResume(after: trigger) else { return false }
        scrollFollow.resumeAutomatically()
        return true
    }

    private func makeRowMotion(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID?,
        spacing: CGFloat,
        anchor: UnitPoint,
        layoutContext: LyricsRowLayoutContext,
        viewportHeight: CGFloat,
        requiresScrollableInspectorLines: Bool
    ) -> LyricsRowMotion? {
        guard !reduceMotion,
              !rowMotion.isActive,
              let oldID,
              let newID,
              let oldIndex = lines.firstIndex(where: { $0.id == oldID }),
              let newIndex = lines.firstIndex(where: { $0.id == newID }),
              abs(newIndex - oldIndex) == 1,
              !requiresScrollableInspectorLines
                || oldIndex >= LyricsScrollBehavior.leadingVisibleLineCount
                    && newIndex >= LyricsScrollBehavior.leadingVisibleLineCount,
              let oldHeight = rowMeasurements.height(for: lines[oldIndex], in: layoutContext),
              let newHeight = rowMeasurements.height(for: lines[newIndex], in: layoutContext)
        else { return nil }

        if requiresScrollableInspectorLines {
            guard rowMeasurements.hasStableInspectorHeight(for: lines[oldIndex], in: layoutContext),
                  rowMeasurements.hasStableInspectorHeight(for: lines[newIndex], in: layoutContext) else { return nil }
        }

        let travel: CGFloat
        if newIndex > oldIndex {
            travel = oldHeight * (1 - anchor.y) + spacing + newHeight * anchor.y
        } else {
            travel = -(newHeight * (1 - anchor.y) + spacing + oldHeight * anchor.y)
        }

        guard abs(travel) <= viewportHeight * LyricsRowMotion.maximumViewportTravel else {
            return nil
        }

        return LyricsRowMotion(
            trigger: rowMotion.trigger &+ 1,
            oldIndex: oldIndex,
            newIndex: newIndex,
            travel: travel,
            isActive: true,
            totalDuration: LyricsRowMotion.totalDuration(for: presentation)
        )
    }

    private func scrollInspector(
        to lineID: LyricsLine.ID?,
        using proxy: ScrollViewProxy,
        animated: Bool
    ) {
        let scroll = {
            if let lineID,
                let activeIndex = lines.firstIndex(where: { $0.id == lineID }),
               activeIndex >= LyricsScrollBehavior.leadingVisibleLineCount {
                proxy.scrollTo(lineID, anchor: LyricsScrollBehavior.inspectorAnchor)
            } else {
                proxy.scrollTo(LyricsScrollMarker.top, anchor: .top)
            }
        }

        if animated && !reduceMotion {
            withAnimation(
                .smooth(duration: 0.82, extraBounce: 0)
                    .delay(0.06),
                scroll
            )
        } else {
            scroll()
        }
    }

    private func lyricsStack(
        activeIndex: Int?,
        spacing: CGFloat,
        layoutContext: LyricsRowLayoutContext,
        nowPlayingViewportHeight: CGFloat,
        onSeek: @escaping (LyricsLine) -> Void
    ) -> some View {
#if os(iOS)
        LazyVStack(alignment: .leading, spacing: spacing) {
            lyricsRows(
                activeIndex: activeIndex,
                layoutContext: layoutContext,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                onSeek: onSeek
            )
        }
#else
        VStack(alignment: .leading, spacing: spacing) {
            lyricsRows(
                activeIndex: activeIndex,
                layoutContext: layoutContext,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                onSeek: onSeek
            )
        }
#endif
    }

    private func lyricsRows(
        activeIndex: Int?,
        layoutContext: LyricsRowLayoutContext,
        nowPlayingViewportHeight: CGFloat? = nil,
        onSeek: @escaping (LyricsLine) -> Void
    ) -> some View {
        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
            TimedLyricsLineButton(
                line: line,
                isActive: line.id == activeLineID,
                isNextLine: activeLineID != nil && activeIndex.map { index == $0 + 1 } == true,
                distanceFromActive: activeIndex.map { abs(index - $0) },
                presentation: presentation,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                onSeek: { onSeek(line) }
            )
            .onGeometryChange(for: LyricsRowGeometry.self) { geometry in
                LyricsRowGeometry(height: geometry.size.height, line: line, context: layoutContext)
            } action: { measurement in
                rowMeasurements.record(measurement.height, for: measurement.line, in: measurement.context)
            }
            .background {
                if presentation == .inspector {
                    InspectorLyricsLineHeightProbes(line: line, layoutContext: layoutContext) { regular, active in
                        rowMeasurements.recordInspector(regular: regular, active: active, for: line, in: layoutContext)
                    }
                }
            }
            .modifier(
                LyricsRowMotionModifier(
                    lineIndex: index,
                    motion: rowMotion,
                    presentation: presentation,
                    reduceMotion: reduceMotion
                )
            )
#if os(iOS)
            .modifier(
                IOSLyricsScrollWaveModifier(
                    lineIndex: index,
                    wave: presentation == .nowPlaying ? scrollWave : LyricsScrollWave(),
                    reduceMotion: reduceMotion
                )
            )
#endif
            .id(line.id)
        }
    }

    private func measurementContext(width: CGFloat) -> LyricsRowLayoutContext {
        LyricsRowLayoutContext(width: width, dynamicTypeSize: dynamicTypeSize, isInspector: presentation == .inspector)
    }
}

private enum LyricsScrollMarker: Hashable {
    case top
}

private enum LyricsScrollBehavior {
    static let leadingVisibleLineCount = 4
    static let inspectorAnchor = UnitPoint(x: 0.5, y: 0.36)
    static let nowPlayingAnchor = UnitPoint(x: 0.5, y: 0.30)
    static let nowPlayingScrollDuration = LyricsScrollWave.duration
    static let nowPlayingScrollAnimation = Animation.smooth(
        duration: nowPlayingScrollDuration,
        extraBounce: 0
    )
    static let scrollAnimationDuration: TimeInterval = 0.88
    static let manualBrowseResumeDelay: TimeInterval = 3
    static let nowPlayingEmphasisAnimation = Animation.smooth(
        duration: 0.15,
        extraBounce: 0
    )
}

private struct LyricsRowMotion: Equatable {
    var trigger = 0
    var oldIndex: Int?
    var newIndex: Int?
    var travel: CGFloat = 0
    var isActive = false
    var totalDuration: TimeInterval = 0

    static let maximumViewportTravel: CGFloat = 0.9

    static func totalDuration(for presentation: LyricsPresentation) -> TimeInterval {
        baseLead(for: presentation)
            + delayCap(for: presentation)
            + moveDuration(for: presentation)
    }

    static func baseLead(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.035
        case .nowPlaying: 0
        }
    }

    static func delayStep(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.030
        case .nowPlaying: 0.030
        }
    }

    static func delayCap(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.12
        case .nowPlaying: 0.09
        }
    }

    static func moveDuration(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.38
        case .nowPlaying: 0.32
        }
    }
}

private struct LyricsRowMotionModifier: ViewModifier {
    let lineIndex: Int
    let motion: LyricsRowMotion
    let presentation: LyricsPresentation
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: targetOffset)
            .animation(rowAnimation, value: motion.trigger)
    }

    private var targetOffset: CGFloat {
        guard !reduceMotion, motion.isActive else { return 0 }
        return -motion.travel
    }

    private var motionDelay: TimeInterval {
        guard let oldIndex = motion.oldIndex,
              let newIndex = motion.newIndex else { return 0 }

        let direction = newIndex > oldIndex ? 1 : -1
        // The incoming line starts immediately; only following lines trail it.
        let leadIndex = presentation == .nowPlaying ? newIndex : oldIndex
        let distanceFromOld = (lineIndex - leadIndex) * direction
        guard distanceFromOld > 0 else {
            return LyricsRowMotion.baseLead(for: presentation)
        }
        return LyricsRowMotion.baseLead(for: presentation) + min(
            Double(distanceFromOld) * LyricsRowMotion.delayStep(for: presentation),
            LyricsRowMotion.delayCap(for: presentation)
        )
    }

    private var rowAnimation: Animation? {
        guard motion.isActive, !reduceMotion else { return nil }
        return .smooth(
            duration: LyricsRowMotion.moveDuration(for: presentation),
            extraBounce: 0
        )
        .delay(motionDelay)
    }
}

private struct NowPlayingLyricsTopFadeMask: View {
    let viewportHeight: CGFloat

    private var fadeHeight: CGFloat {
        let adaptiveHeight = min(max(viewportHeight * 0.18, 48), 108)
        let focusHeight = viewportHeight * LyricsScrollBehavior.nowPlayingAnchor.y
        return min(adaptiveHeight, focusHeight)
    }

    private var fadeEndLocation: CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return min(fadeHeight / viewportHeight, 1)
    }

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: fadeEndLocation),
                .init(color: .black, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct InspectorLyricsLineHeightProbes: View {
    let line: LyricsLine
    let layoutContext: LyricsRowLayoutContext
    let onChange: (_ regularHeight: CGFloat, _ activeHeight: CGFloat) -> Void

    @State private var regularMeasurement: LyricsRowGeometry?
    @State private var activeMeasurement: LyricsRowGeometry?

    var body: some View {
        ZStack(alignment: .topLeading) {
            probe(originalWeight: .regular, translatedWeight: .regular)
                .onGeometryChange(for: LyricsRowGeometry.self) { geometry in
                    LyricsRowGeometry(height: geometry.size.height, line: line, context: layoutContext)
                } action: { measurement in
                    guard measurement.height.isFinite, measurement.height > 0 else { return }
                    regularMeasurement = measurement
                    reportIfReady()
                }

            probe(originalWeight: .bold, translatedWeight: .semibold)
                .onGeometryChange(for: LyricsRowGeometry.self) { geometry in
                    LyricsRowGeometry(height: geometry.size.height, line: line, context: layoutContext)
                } action: { measurement in
                    guard measurement.height.isFinite, measurement.height > 0 else { return }
                    activeMeasurement = measurement
                    reportIfReady()
                }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func probe(
        originalWeight: Font.Weight,
        translatedWeight: Font.Weight
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(line.original)
                .font(LyricsPresentation.inspector.originalFont)
                .fontWeight(originalWeight)
                .fixedSize(horizontal: false, vertical: true)
            if let translation = line.translated, !translation.isEmpty {
                Text(translation)
                    .font(LyricsPresentation.inspector.translatedFont)
                    .fontWeight(translatedWeight)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reportIfReady() {
        guard let regularMeasurement, let activeMeasurement,
              regularMeasurement.context == layoutContext,
              activeMeasurement.context == layoutContext,
              regularMeasurement.line == line, activeMeasurement.line == line else { return }
        onChange(regularMeasurement.height, activeMeasurement.height)
    }
}

private struct TimedLyricsLineButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    let line: LyricsLine
    let isActive: Bool
    let isNextLine: Bool
    let distanceFromActive: Int?
    let presentation: LyricsPresentation
    let nowPlayingViewportHeight: CGFloat?
    let onSeek: () -> Void

    var body: some View {
        Button(action: onSeek) {
            lyricsText(
                originalWeight: originalFontWeight,
                translatedWeight: translatedFontWeight
            )
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive || isHoverHighlighted ? .primary : .secondary)
        .modifier(
            LyricsVisualFocusModifier(
                presentation: presentation,
                fallbackBlurRadius: blurRadius,
                fallbackOpacity: visualOpacity,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                isHoverHighlighted: isHoverHighlighted,
                isActive: isActive,
                isNextLine: isNextLine
            )
        )
        .scaleEffect(
            isActive ? activeScale : (isHoverHighlighted ? 1.015 : 1),
            anchor: .leading
        )
        .zIndex(isActive ? 1 : 0)
        .animation(
            reduceMotion ? nil : distanceAnimation,
            value: distanceFromActive
        )
        .animation(
            .smooth(duration: 0.18, extraBounce: 0),
            value: isHovering
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isActive ? "当前歌词" : "")
        .accessibilityHint("跳转到这句歌词")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func lyricsText(
        originalWeight: Font.Weight,
        translatedWeight: Font.Weight
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(line.original)
                .font(presentation.originalFont)
                .fontWeight(originalWeight)
                .fixedSize(horizontal: false, vertical: true)
            if let translation = line.translated, !translation.isEmpty {
                Text(translation)
                    .font(presentation.translatedFont)
                    .fontWeight(translatedWeight)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var clampedDistance: CGFloat {
        CGFloat(min(distanceFromActive ?? 1, 8))
    }

    private var isHoverHighlighted: Bool {
        isHovering && !isActive
    }

    private var originalFontWeight: Font.Weight {
        switch presentation {
        case .inspector:
            isActive ? .bold : .regular
        case .nowPlaying:
            .semibold
        }
    }

    private var translatedFontWeight: Font.Weight {
        switch presentation {
        case .inspector:
            isActive ? .semibold : .regular
        case .nowPlaying:
            .medium
        }
    }

    private var blurRadius: CGFloat {
        guard !isActive, !isHoverHighlighted else { return 0 }
        switch presentation {
        case .inspector:
            return min(0.7, 0.08 + max(0, clampedDistance - 1) * 0.09)
        case .nowPlaying:
            return min(5.5, 0.80 + clampedDistance * 0.85)
        }
    }

    private var visualOpacity: Double {
        guard !isActive else { return 1 }
        if isHoverHighlighted { return 0.96 }
        switch presentation {
        case .inspector:
            return max(0.72, 0.92 - Double(clampedDistance) * 0.025)
        case .nowPlaying:
            return max(0.44, 0.88 - Double(clampedDistance) * 0.065)
        }
    }

    private var activeScale: CGFloat {
        switch presentation {
        case .inspector: 1.14
        case .nowPlaying: 1
        }
    }

    private var distanceAnimation: Animation {
        switch presentation {
        case .inspector:
            .smooth(duration: 0.42, extraBounce: 0)
        case .nowPlaying:
            LyricsScrollBehavior.nowPlayingEmphasisAnimation
        }
    }

    private var accessibilityLabel: String {
        if let translation = line.translated, !translation.isEmpty {
            return "\(line.original)，\(translation)"
        }
        return line.original
    }
}

private struct LyricsVisualFocusModifier: ViewModifier {
    let presentation: LyricsPresentation
    let fallbackBlurRadius: CGFloat
    let fallbackOpacity: Double
    let nowPlayingViewportHeight: CGFloat?
    let isHoverHighlighted: Bool
    let isActive: Bool
    let isNextLine: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch presentation {
        case .inspector:
            content
                .opacity(fallbackOpacity)
                .blur(radius: fallbackBlurRadius)
        case .nowPlaying:
            content.visualEffect { effect, geometry in
                let lineFrame = geometry.frame(in: .scrollView(axis: .vertical))
                let viewportHeight = nowPlayingViewportHeight ?? 0
                let focusY = viewportHeight * 0.30
                let distanceFromFocus = max(0, abs(lineFrame.midY - focusY) - 28)
                let baseBlur = min(9.5, distanceFromFocus / 70 * 3)
#if os(iOS)
                // Preview the upcoming line with only a slight blur. Its
                // secondary foreground keeps the current line emphasized.
                let previewsNextLine = isNextLine
#else
                let previewsNextLine = false
#endif
                let isHighlighted = isActive || isHoverHighlighted
                let blur = isHighlighted ? 0 : (previewsNextLine ? 0.6 : baseBlur)
                let baseOpacity = max(0.38, 1 - Double(distanceFromFocus / 430))
                let opacity = isHighlighted || previewsNextLine ? 1 : baseOpacity

                return effect
                    .opacity(opacity)
                    .blur(radius: blur)
            }
        }
    }
}

private struct PlainLyricsView: View {
    let original: String
    let translated: String?
    let presentation: LyricsPresentation

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text(original)
                    .font(presentation.plainOriginalFont)
                if let translated, !translated.isEmpty {
                    Text(translated)
                        .font(presentation.plainTranslatedFont)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}

private struct LyricsLoadingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在载入歌词…")
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

private struct LyricsStatusView: View {
    let systemName: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemName)
                .font(.title2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.secondary)
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}
