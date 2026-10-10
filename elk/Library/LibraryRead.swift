import SwiftUI
import SwiftData

/// Observe a committed value revision without keeping persistent models alive
/// in the view tree. The environment context identifies the library only.
@propertyWrapper
struct LibraryRead: DynamicProperty {
    @Environment(\.modelContext) private var context

    var wrappedValue: LibraryReadSnapshot {
        LibraryReadStore.shared(in: context).snapshot
    }
}
