import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView {
            SidebarView()
        } detail: {
            VStack(spacing: 0) {
                QueueListView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if appState.showInspector {
                    Divider()
                    TransferInspectorView()
                        .frame(minHeight: 195, maxHeight: 240)
                }

                Divider()
                footerBar
            }
            .navigationTitle(appState.selectedFilter.title)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        appState.showNewDownloadSheet = true
                    } label: {
                        Label("新建下载", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("新建下载 (⌘N)")

                    Button {
                        appState.toggleAll()
                    } label: {
                        Image(systemName: appState.activeDownloadCount > 0 ? "pause.fill" : "play.fill")
                    }
                    .help(appState.activeDownloadCount > 0 ? "全部暂停" : "全部继续")

                    Button {
                        appState.showInspector.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .help("显示或隐藏详情面板 (⌘I)")
                }
            }
            .searchable(text: $state.searchText, isPresented: $state.isSearchPresented, placement: .toolbar, prompt: "搜索下载")
        }
        .sheet(isPresented: $state.showNewDownloadSheet) {
            NewDownloadSheet()
                .environment(appState)
        }
        .alert(
            "操作提示",
            isPresented: Binding(
                get: { appState.alertMessage != nil },
                set: { if !$0 { appState.alertMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(appState.alertMessage ?? "")
        }
        .onKeyPress(.space) {
            if let id = appState.selectedJobID,
               !appState.showNewDownloadSheet,
               !appState.isSearchPresented {
                appState.togglePause(id)
                return .handled
            }
            return .ignored
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Label(ByteFormatting.formatSpeed(appState.totalSpeedBytesPerSec), systemImage: "arrow.down")
                .font(.caption.bold())
                .monospacedDigit()
            Text("\(appState.activeDownloadCount) 项下载中")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Text(appState.engineStatusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
                .frame(height: 12)
            SettingsLink {
                Text(appState.globalSpeedLimitMBps > 0 ? "限速 \(appState.globalSpeedLimitMBps) MB/s" : "不限速")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.bar))
    }
}
