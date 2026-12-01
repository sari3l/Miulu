import SwiftUI

protocol LibrarySortOption: CaseIterable, Hashable {
    var title: String { get }
}

enum LibrarySortDirection: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: Self { self }
    var title: String { self == .ascending ? "升序" : "降序" }

    func includes(_ comparison: ComparisonResult) -> Bool {
        comparison == (self == .ascending ? .orderedAscending : .orderedDescending)
    }
}

/// One native toolbar menu for filtering and ordering a library collection.
struct LibraryFilterSortMenu<Option: LibrarySortOption, Actions: View>: View {
    let allTitle: String
    @Binding var favoritesOnly: Bool
    @Binding var field: Option
    @Binding var direction: LibrarySortDirection
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        Menu {
            Picker("筛选", selection: $favoritesOnly) {
                Text(allTitle).tag(false)
                Text("仅喜爱").tag(true)
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Menu("排序选项") {
                Picker("排序字段", selection: $field) {
                    ForEach(Array(Option.allCases), id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Divider()

                Picker("排序方向", selection: $direction) {
                    ForEach(LibrarySortDirection.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            actions()
        } label: {
            Label("筛选与排序", systemImage: "line.3.horizontal.decrease")
        }
        .tint(.primary)
        .menuIndicator(.hidden)
        .help("筛选与排序")
        .accessibilityLabel("筛选与排序")
        .accessibilityValue("\(favoritesOnly ? "仅喜爱" : allTitle)，\(field.title)，\(direction.title)")
    }
}

extension LibraryFilterSortMenu where Actions == EmptyView {
    init(allTitle: String, favoritesOnly: Binding<Bool>, field: Binding<Option>, direction: Binding<LibrarySortDirection>) {
        self.init(allTitle: allTitle, favoritesOnly: favoritesOnly, field: field, direction: direction) {
            EmptyView()
        }
    }
}

func libraryCompare<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
    if lhs < rhs { return .orderedAscending }
    if lhs > rhs { return .orderedDescending }
    return .orderedSame
}
