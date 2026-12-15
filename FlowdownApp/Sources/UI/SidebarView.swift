import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var appState

    private let statusFilters: [(SidebarFilter, String, Color)] = [
        (.all, "arrow.down.to.line.circle.fill", .blue),
        (.downloading, "waveform.path.ecg", .blue),
        (.paused, "pause.circle.fill", .orange),
        (.completed, "checkmark.circle.fill", .green)
    ]

    var body: some View {
        @Bindable var state = appState

        List(selection: $state.selectedFilter) {
            Section {
                ForEach(statusFilters, id: \.0) { filter, icon, color in
                    sidebarRow(filter: filter, icon: icon, color: color)
                        .tag(filter)
                }
            }

            Section("文件类型") {
                ForEach(FileCategory.allCases, id: \.self) { category in
                    sidebarRow(
                        filter: .category(category),
                        icon: category.iconName,
                        color: categoryColor(category)
                    )
                    .tag(SidebarFilter.category(category))
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 250)
    }

    private func sidebarRow(filter: SidebarFilter, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 18)
            Text(filter.title)
                .lineLimit(1)
            Spacer()
            let count = appState.count(for: filter)
            if count > 0 || filter == .all {
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }

    private func categoryColor(_ category: FileCategory) -> Color {
        switch category {
        case .model: return .purple
        case .app: return .blue
        case .video: return .pink
        case .archive: return .orange
        case .other: return .gray
        }
    }
}
