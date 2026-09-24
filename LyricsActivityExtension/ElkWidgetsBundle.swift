import SwiftUI
import WidgetKit

@main
struct ElkWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ElkLyricsLiveActivity()
        ElkRecentlyPlayedWidget()
        ElkRecommendationsWidget()
        ElkLyricsWidget()
    }
}
