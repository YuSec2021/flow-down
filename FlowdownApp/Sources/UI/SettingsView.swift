import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var resolvedPathText: String = "检查中…"

    var body: some View {
        @Bindable var state = appState

        Form {
            Section("下载参数") {
                Picker("默认单文件最大并发请求数", selection: $state.defaultMaxConnections) {
                    ForEach([1, 2, 4, 8, 16], id: \.self) { n in
                        Text("\(n) 路").tag(n)
                    }
                }

                HStack {
                    Text("总限速（MB/s，0 表示不限速）")
                    Spacer()
                    TextField("0", value: $state.globalSpeedLimitMBps, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                }

                Picker("外观", selection: $state.appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
            }

            Section("aria2c 引擎") {
                LabeledContent("当前解析路径") {
                    Text(resolvedPathText)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    TextField("留空自动使用内置或本机 aria2c", text: $state.customAria2Path)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") {
                        pickAria2Binary()
                    }
                }
            }

            Section("开源许可声明") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Flowdown 使用独立进程方式调用 aria2（GPL-2.0-or-later）执行 HTTP/HTTPS 分段下载。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Link("aria2 源代码与许可信息（github.com/aria2/aria2）", destination: URL(string: "https://github.com/aria2/aria2")!)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 390)
        .task {
            await refreshResolvedPath()
        }
        .onChange(of: appState.customAria2Path) { _, _ in
            Task { await refreshResolvedPath() }
        }
    }

    private func refreshResolvedPath() async {
        let path = await appState.queue.resolvedEnginePath()
        resolvedPathText = path ?? "未找到可执行文件"
    }

    private func pickAria2Binary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.customAria2Path = url.path
        }
    }
}
