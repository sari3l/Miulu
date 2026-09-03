import Foundation
import Observation

enum TrackRowHoverID: Hashable {
    case localTrack(UUID)
    case playlistEntry(UUID)
    case remoteTrack(String)
}

@Observable
@MainActor
final class TrackRowHoverState {
    private(set) var hoveredRowID: TrackRowHoverID?

    func setHovered(_ rowID: TrackRowHoverID) {
        guard hoveredRowID != rowID else { return }
        hoveredRowID = rowID
    }

    func clearHovered(_ rowID: TrackRowHoverID) {
        guard hoveredRowID == rowID else { return }
        hoveredRowID = nil
    }

    func isHovered(_ rowID: TrackRowHoverID) -> Bool {
        hoveredRowID == rowID
    }
}
