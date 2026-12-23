import SwiftUI

@available(iOS 17.0, *)
struct PlaylistFilterMenu: View {
    @Binding var sort: LocalPlaylistVideoSort
    @Binding var filters: SearchVideoFilters
    var includesCustomOrder = true
    var foregroundColor: Color = .primary
    let onCustomRange: (MediaFilterCustomRange) -> Void

    private var isActive: Bool {
        filters.isActive || sort != .custom
    }

    var body: some View {
        Menu {
            Menu {
                Picker("Sort videos", selection: $sort) {
                    ForEach(sortOptions) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                FilterMenuLabels.category("Sort by", active: sort != .custom)
            }
            Divider()
            Menu {
                Picker("Watch history", selection: $filters.watch) {
                    ForEach(SearchVideoFilters.Watch.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                FilterMenuLabels.category("Watch history", active: filters.watch != .all)
            }
            Menu {
                ForEach(SearchVideoFilters.Uploaded.allCases) { option in
                    Button {
                        if option == .custom {
                            onCustomRange(.uploaded)
                        } else {
                            filters.uploaded = option
                        }
                    } label: {
                        FilterMenuLabels.option(option.title, selected: filters.uploaded == option)
                    }
                }
            } label: {
                FilterMenuLabels.category("Upload date", active: filters.uploaded != .anytime)
            }
            Menu {
                ForEach(SearchVideoFilters.Length.allCases) { option in
                    Button {
                        if option == .custom {
                            onCustomRange(.length)
                        } else {
                            filters.length = option
                        }
                    } label: {
                        FilterMenuLabels.option(option.title, selected: filters.length == option)
                    }
                }
            } label: {
                FilterMenuLabels.category("Length", active: filters.length != .any)
            }
            Menu {
                ForEach(SearchVideoFilters.Views.allCases) { option in
                    Button {
                        if option == .custom {
                            onCustomRange(.views)
                        } else {
                            filters.views = option
                        }
                    } label: {
                        FilterMenuLabels.option(option.title, selected: filters.views == option)
                    }
                }
            } label: {
                FilterMenuLabels.category("Views", active: filters.views != .any)
            }
            Divider()
            Button("Reset Filters") {
                filters = SearchVideoFilters()
                sort = .custom
            }
            .disabled(!isActive)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(foregroundColor)
                .overlay(alignment: .topTrailing) {
                    FilterMenuLabels.activeDot(isActive: isActive, color: foregroundColor)
                        .offset(x: 4, y: -4)
                }
        }
        .transaction { $0.animation = nil }
        .accessibilityLabel("Sort and filter")
        .accessibilityValue(isActive ? "On" : "Off")
    }

    private var sortOptions: [LocalPlaylistVideoSort] {
        includesCustomOrder
            ? LocalPlaylistVideoSort.allCases
            : LocalPlaylistVideoSort.allCases.filter { $0 != .custom }
    }
}
