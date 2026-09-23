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
                    title: "暂无歌词",
                    message: "这首歌曲暂时没有可用歌词"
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
    @State private var nowPlayingScrollTargetID: LyricsLine.ID?
    @State private var rowMotion = LyricsRowMotion()
    @State private var rowMotionTargetID: LyricsLine.ID?
    @State private var rowHeights: [LyricsLine.ID: CGFloat] = [:]
    @State private var inspectorRegularRowHeights: [LyricsLine.ID: CGFloat] = [:]
    @State private var inspectorActiveRowHeights: [LyricsLine.ID: CGFloat] = [:]
    @State private var isCatchingUpScroll = false
    @State private var catchUpTrigger = 0
    @State private var isManuallyBrowsing = false
    @State private var isManualScrollInFlight = false
    @State private var manualBrowseTrigger = 0

    let lines: [LyricsLine]
    let activeLineID: LyricsLine.ID?
    let presentation: LyricsPresentation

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
    }

    private func nowPlayingLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        let lineSpacing = max(
            presentation.lineSpacing,
            min(96, geometry.size.height / 6.4 - 30)
        )

        return ScrollView(.vertical, showsIndicators: false) {
            lyricsStack(
                activeIndex: activeIndex,
                spacing: lineSpacing,
                nowPlayingViewportHeight: geometry.size.height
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
            id: $nowPlayingScrollTargetID,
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
        .onAppear {
            nowPlayingScrollTargetID = activeLineID
        }
        .onChange(of: activeLineID) { oldID, newID in
            guard newID != oldID, let newID else { return }
            positionNowPlaying(
                from: oldID,
                to: newID,
                spacing: lineSpacing,
                viewportHeight: geometry.size.height
            )
        }
        .onScrollPhaseChange { _, newPhase in
            handleScrollPhase(newPhase)
        }
        .task(id: rowMotion.trigger) {
            await completeNowPlayingRowMotion()
        }
        .task(id: catchUpTrigger) {
            await completeCatchUpScroll()
        }
        .task(id: manualBrowseTrigger) {
            await resumeNowPlayingAfterManualBrowse()
        }
    }

    private func inspectorLyrics(
        in geometry: GeometryProxy,
        activeIndex: Int?
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: presentation.lineSpacing) {
                    Color.clear
                        .frame(height: 6)
                        .id(LyricsScrollMarker.top)
                        .accessibilityHidden(true)

                    lyricsRows(activeIndex: activeIndex)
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
                    viewportHeight: geometry.size.height
                )
            }
            .onScrollPhaseChange { _, newPhase in
                handleScrollPhase(newPhase)
            }
            .task(id: rowMotion.trigger) {
                await completeInspectorRowMotion(using: proxy)
            }
            .task(id: catchUpTrigger) {
                await completeCatchUpScroll()
            }
            .task(id: manualBrowseTrigger) {
                await resumeInspectorAfterManualBrowse(using: proxy)
            }
        }
    }

    private func positionNowPlaying(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID,
        spacing: CGFloat,
        viewportHeight: CGFloat
    ) {
        // Let an in-flight wave finish instead of snapping every row back to zero.
        // The completion step catches up to the newest active line if playback
        // advanced again while the rows were moving.
        guard !isManuallyBrowsing else { return }
        guard !rowMotion.isActive else { return }
        if isCatchingUpScroll {
            catchUpTrigger &+= 1
            withAnimation(LyricsScrollBehavior.nowPlayingScrollAnimation) {
                nowPlayingScrollTargetID = newID
            }
            return
        }

        guard let motion = makeRowMotion(
            from: oldID,
            to: newID,
            spacing: spacing,
            anchor: LyricsScrollBehavior.nowPlayingAnchor,
            viewportHeight: viewportHeight,
            requiresScrollableInspectorLines: false
        ) else {
            beginCatchUpScroll()
            withAnimation(LyricsScrollBehavior.nowPlayingScrollAnimation) {
                nowPlayingScrollTargetID = newID
            }
            return
        }

        rowMotionTargetID = newID
        rowMotion = motion
    }

    private func positionInspector(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID?,
        using proxy: ScrollViewProxy,
        viewportHeight: CGFloat
    ) {
        guard !isManuallyBrowsing else { return }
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
              !isManuallyBrowsing else { return }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rowMotion.isActive = false
            rowMotionTargetID = nil
            nowPlayingScrollTargetID = targetID
        }

        guard let latestID = player.activeLyricsLineID,
              latestID != targetID else { return }
        beginCatchUpScroll()
        withAnimation(LyricsScrollBehavior.nowPlayingScrollAnimation) {
            nowPlayingScrollTargetID = latestID
        }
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
              !isManuallyBrowsing else { return }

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
                    LyricsScrollBehavior.scrollAnimationDuration * 1_000_000_000
                )
            )
        } catch {
            return
        }

        guard !Task.isCancelled,
              catchUpTrigger == trigger else { return }
        isCatchingUpScroll = false
    }

    private func beginManualBrowsing() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isManuallyBrowsing = true
            isManualScrollInFlight = true
            manualBrowseTrigger &+= 1
            rowMotion.isActive = false
            rowMotionTargetID = nil
            isCatchingUpScroll = false
            catchUpTrigger &+= 1
        }
    }

    private func handleScrollPhase(_ phase: ScrollPhase) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            beginManualBrowsing()
        case .idle:
            guard isManuallyBrowsing else { return }
            isManualScrollInFlight = false
            manualBrowseTrigger &+= 1
        case .animating:
            break
        }
    }

    @MainActor
    private func resumeNowPlayingAfterManualBrowse() async {
        guard await waitForManualBrowseResume() else { return }
        // The view's activeLineID is a snapshot from before the suspension.
        // Read the live player so resuming goes straight to the current line.
        guard let latestID = player.activeLyricsLineID else { return }
        beginCatchUpScroll()
        withAnimation(LyricsScrollBehavior.nowPlayingScrollAnimation) {
            nowPlayingScrollTargetID = latestID
        }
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
        let trigger = manualBrowseTrigger
        guard isManuallyBrowsing else { return false }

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
              manualBrowseTrigger == trigger,
              !isManualScrollInFlight else { return false }
        isManuallyBrowsing = false
        return true
    }

    private func resumeAutomaticScrolling() {
        isManuallyBrowsing = false
        isManualScrollInFlight = false
        manualBrowseTrigger &+= 1
    }

    private func makeRowMotion(
        from oldID: LyricsLine.ID?,
        to newID: LyricsLine.ID?,
        spacing: CGFloat,
        anchor: UnitPoint,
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
              let oldHeight = rowHeights[oldID],
              let newHeight = rowHeights[newID]
        else { return nil }

        if requiresScrollableInspectorLines {
            guard inspectorRowHasStableHeight(oldID),
                  inspectorRowHasStableHeight(newID) else { return nil }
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

        if animated {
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
        nowPlayingViewportHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            lyricsRows(
                activeIndex: activeIndex,
                nowPlayingViewportHeight: nowPlayingViewportHeight
            )
        }
    }

    private func lyricsRows(
        activeIndex: Int?,
        nowPlayingViewportHeight: CGFloat? = nil
    ) -> some View {
        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
            TimedLyricsLineButton(
                line: line,
                isActive: line.id == activeLineID,
                distanceFromActive: activeIndex.map { abs(index - $0) },
                presentation: presentation,
                nowPlayingViewportHeight: nowPlayingViewportHeight,
                onSeek: resumeAutomaticScrolling
            )
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { height in
                guard height > 0,
                      abs((rowHeights[line.id] ?? 0) - height) > 0.5 else { return }
                rowHeights[line.id] = height
            }
            .background {
                if presentation == .inspector {
                    InspectorLyricsLineHeightProbes(line: line) { regular, active in
                        inspectorRegularRowHeights[line.id] = regular
                        inspectorActiveRowHeights[line.id] = active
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
            .id(line.id)
        }
    }

    private func inspectorRowHasStableHeight(_ lineID: LyricsLine.ID) -> Bool {
        guard let regularHeight = inspectorRegularRowHeights[lineID],
              let activeHeight = inspectorActiveRowHeights[lineID] else { return false }
        return abs(regularHeight - activeHeight) <= 0.5
    }
}

private enum LyricsScrollMarker: Hashable {
    case top
}

private enum LyricsScrollBehavior {
    static let leadingVisibleLineCount = 4
    static let inspectorAnchor = UnitPoint(x: 0.5, y: 0.36)
    static let nowPlayingAnchor = UnitPoint(x: 0.5, y: 0.30)
    static let nowPlayingScrollAnimation = Animation.smooth(
        duration: 0.82,
        extraBounce: 0
    ).delay(0.06)
    static let scrollAnimationDuration: TimeInterval = 0.88
    static let manualBrowseResumeDelay: TimeInterval = 3
    static let nowPlayingEmphasisAnimation = Animation.smooth(
        duration: 0.72,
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
        case .nowPlaying: 0.050
        }
    }

    static func delayStep(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.030
        case .nowPlaying: 0.045
        }
    }

    static func delayCap(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.12
        case .nowPlaying: 0.18
        }
    }

    static func moveDuration(for presentation: LyricsPresentation) -> TimeInterval {
        switch presentation {
        case .inspector: 0.38
        case .nowPlaying: 0.50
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
        let distanceFromOld = (lineIndex - oldIndex) * direction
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
    let onChange: (_ regularHeight: CGFloat, _ activeHeight: CGFloat) -> Void

    @State private var regularHeight: CGFloat = 0
    @State private var activeHeight: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            probe(originalWeight: .regular, translatedWeight: .regular)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.height
                } action: { height in
                    guard height > 0 else { return }
                    regularHeight = height
                    reportIfReady()
                }

            probe(originalWeight: .bold, translatedWeight: .semibold)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.height
                } action: { height in
                    guard height > 0 else { return }
                    activeHeight = height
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
        guard regularHeight > 0, activeHeight > 0 else { return }
        onChange(regularHeight, activeHeight)
    }
}

private struct TimedLyricsLineButton: View {
    @Environment(PlayerController.self) private var player
    @State private var isHovering = false

    let line: LyricsLine
    let isActive: Bool
    let distanceFromActive: Int?
    let presentation: LyricsPresentation
    let nowPlayingViewportHeight: CGFloat?
    let onSeek: () -> Void

    var body: some View {
        Button {
            onSeek()
            player.seek(TimeInterval(line.startTimeMilliseconds) / 1_000)
        } label: {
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
                isHoverHighlighted: isHoverHighlighted
            )
        )
        .scaleEffect(
            isActive ? activeScale : (isHoverHighlighted ? 1.015 : 1),
            anchor: .leading
        )
        .zIndex(isActive ? 1 : 0)
        .animation(
            distanceAnimation,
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
                let blur = isHoverHighlighted ? 0 : baseBlur
                let baseOpacity = max(0.38, 1 - Double(distanceFromFocus / 430))
                let opacity = isHoverHighlighted ? 1 : baseOpacity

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
