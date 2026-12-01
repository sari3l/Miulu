import SwiftUI
import WidgetKit

@main
struct MiuluWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MiuluLyricsLiveActivity()
        MiuluRecentlyPlayedWidget()
        MiuluRecommendationsWidget()
        MiuluLyricsWidget()
    }
}
