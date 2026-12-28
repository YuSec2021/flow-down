import SwiftUI

enum MediaResolution {
    case loading
    case resolved(ResolvedMedia)
    case failed(String, needsAuthentication: Bool = false)
}

/// Title, duration and quality picker shown in the new-download sheet for a YouTube link.
struct YouTubeSection: View {
    let resolution: MediaResolution
    @Binding var selectedOptionID: String?
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if case .resolved(let media) = resolution {
                optionList(media)
                if selectedOption(in: media)?.requiresMerge == true, !MediaMerger.isAvailable {
                    Text("该清晰度的音画分离，需要 ffmpeg 合并。请先在终端运行 brew install ffmpeg。")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.06)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle.fill")
                .foregroundStyle(.red)
            switch resolution {
            case .loading:
                Text("正在解析 YouTube 视频…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                ProgressView()
                    .controlSize(.small)
            case .resolved(let media):
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.title)
                        .font(.caption.bold())
                        .lineLimit(2)
                    if let seconds = media.durationSeconds {
                        Text("时长 \(Self.format(seconds: seconds))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer()
            case .failed(let message, let needsAuthentication):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer()
                HStack(spacing: 6) {
                    if needsAuthentication {
                        SettingsLink {
                            Text("打开设置")
                        }
                        .controlSize(.small)
                    }
                    Button("重试", action: onRetry)
                        .controlSize(.small)
                }
            }
        }
    }

    private func optionList(_ media: ResolvedMedia) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(media.options) { option in
                    optionRow(option)
                }
            }
        }
        .frame(height: min(190, CGFloat(media.options.count) * 30))
    }

    private func optionRow(_ option: MediaOption) -> some View {
        let isSelected = option.id == selectedOptionID
        return Button {
            selectedOptionID = option.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                Text(option.title)
                    .font(.callout)
                Text(option.requiresMerge ? "\(option.detail) · 下载后合并音画" : option.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(option.totalBytes.map(ByteFormatting.formatBytes) ?? "大小未知")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectedOption(in media: ResolvedMedia) -> MediaOption? {
        media.options.first { $0.id == selectedOptionID }
    }

    static func format(seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(
            .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)
        )
    }
}
