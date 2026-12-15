import SwiftUI
import AppKit

struct NewDownloadSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var urlText: String = ""
    @State private var destinationPath: String = ""
    @State private var maxConnections: Int = 8
    @State private var expectedSHA256: String = ""

    private var parsedPreview: HuggingFaceResolver.ResolvedSource? {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return HuggingFaceResolver.resolve(url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建下载")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("下载链接（支持 HTTPS 直链或 Hugging Face 文件链接）")
                    .font(.callout)
                TextField("https://…", text: $urlText)
                    .textFieldStyle(.roundedBorder)
            }

            if let preview = parsedPreview {
                HStack(spacing: 8) {
                    Image(systemName: preview.repoID != nil ? "cube.fill" : "link")
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview.suggestedFileName)
                            .font(.caption.bold())
                            .lineLimit(1)
                        if let repo = preview.repoID, let rev = preview.revision {
                            Text("Hugging Face 仓库 \(repo) @ \(rev)（自动转为 resolve 直链）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("保存到")
                    .font(.callout)
                HStack {
                    TextField("~/Downloads", text: $destinationPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") {
                        pickFolder()
                    }
                }
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("单文件最大并发")
                        .font(.callout)
                    Picker("单文件最大并发", selection: $maxConnections) {
                        ForEach([1, 2, 4, 8, 16], id: \.self) { n in
                            Text("\(n) 路").tag(n)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .frame(width: 110, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text("预期 SHA-256（可选）")
                        .font(.callout)
                    TextField("留空则下载后自动计算", text: $expectedSHA256)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("开始下载") {
                    appState.addDownload(
                        urlString: urlText,
                        destination: destinationPath,
                        maxConnections: maxConnections,
                        expectedSHA256: expectedSHA256
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(parsedPreview == nil || destinationPath.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .frame(width: 480)
        .onAppear {
            destinationPath = appState.defaultDestinationPath
            maxConnections = appState.defaultMaxConnections
            // Auto-fill clipboard URL if it looks like an HTTP(S) link
            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               clip.hasPrefix("http://") || clip.hasPrefix("https://") {
                urlText = clip
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            destinationPath = url.path
            appState.defaultDestinationPath = url.path
        }
    }
}
