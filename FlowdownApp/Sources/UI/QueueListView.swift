import SwiftUI
import AppKit

struct QueueListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            // Column headers matching Flowdown.html
            HStack(spacing: 16) {
                Text("文件名称")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("下载进度")
                    .frame(width: 210, alignment: .leading)
                Text("速度")
                    .frame(width: 92, alignment: .trailing)
                Spacer()
                    .frame(width: 34)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.bar))

            Divider()

            if appState.filteredJobs.isEmpty {
                ContentUnavailableView(
                    "这里没有匹配的下载任务",
                    systemImage: "arrow.down.circle",
                    description: Text("点击右上角「新建下载」或按 ⌘N 添加直链或 Hugging Face 文件链接")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(appState.filteredJobs) { job in
                            JobRowView(
                                job: job,
                                groupStatus: appState.shardGroupStatus(for: job),
                                isSelected: appState.selectedJobID == job.id,
                                onSelect: {
                                    appState.selectedJobID = job.id
                                    appState.showInspector = true
                                },
                                onPrimaryAction: {
                                    if job.state == .completed {
                                        appState.selectedJobID = job.id
                                        appState.inspectorTab = 2
                                        appState.showInspector = true
                                    } else {
                                        appState.togglePause(job.id)
                                    }
                                }
                            )
                            .contextMenu {
                                if job.state != .completed {
                                    Button(job.state.isActive ? "暂停" : "继续") {
                                        appState.togglePause(job.id)
                                    }
                                }
                                Button("在 Finder 中显示") {
                                    appState.revealInFinder(job)
                                }
                                Button("复制下载链接") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(job.urlString, forType: .string)
                                }
                                Divider()
                                Button("仅移除记录") {
                                    appState.removeJob(job.id, deleteFiles: false)
                                }
                                Button("移除并删除文件", role: .destructive) {
                                    appState.removeJob(job.id, deleteFiles: true)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}

private struct JobRowView: View {
    let job: DownloadJob
    let groupStatus: ShardGroupStatus?
    let isSelected: Bool
    let onSelect: () -> Void
    let onPrimaryAction: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            // File badge + name + host/size
            HStack(spacing: 12) {
                FileBadgeView(category: job.category, ext: job.fileExtensionBadge)
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.displayName)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                        .help(job.fileName)
                    HStack(spacing: 4) {
                        Text(job.sourceHost)
                        Text("·")
                        if let total = job.totalBytes {
                            Text(ByteFormatting.formatBytes(total))
                        } else {
                            Text("已收 \(ByteFormatting.formatBytes(job.completedBytes))")
                        }
                        if let groupStatus {
                            Text("·")
                            Text(groupStatus.summaryText)
                                .foregroundStyle(groupStatus.isFullyVerifiedReady ? Color.green : Color.purple)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Progress column
            VStack(alignment: .leading, spacing: 5) {
                if job.state == .completed {
                    Label("已完成", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                } else if job.state == .diskFull {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("磁盘空间不足", systemImage: "externaldrive.badge.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(.orange)
                        if let err = job.lastError, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.orange.opacity(0.9))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .help(job.lastError ?? "磁盘空间不足，请清理空间后继续")
                } else if job.state == .failed {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                        if let err = job.lastError, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red.opacity(0.85))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .help(job.lastError ?? "下载失败")
                } else {
                    HStack {
                        if job.totalBytes != nil {
                            Text(String(format: "%.1f%%", job.progress * 100))
                                .foregroundStyle(job.state == .downloading ? Color.accentColor : Color.secondary)
                        } else {
                            Text(job.state.displayLabel)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let eta = job.etaSeconds {
                            Text(ByteFormatting.formatETA(eta))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(job.state.displayLabel)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()

                    ProgressView(value: job.totalBytes != nil ? job.progress : 0)
                        .progressViewStyle(.linear)
                        .tint(job.state == .downloading ? .accentColor : .secondary)
                }
            }
            .frame(width: 210, alignment: .leading)

            // Speed column
            Text(job.state == .downloading && job.speedBytesPerSec > 0
                 ? ByteFormatting.formatSpeed(job.speedBytesPerSec)
                 : "—")
                .font(.system(size: 13))
                .monospacedDigit()
                .frame(width: 92, alignment: .trailing)

            // Action button with tactile haptic & spring feedback
            TactileRowActionButton(
                iconName: actionIcon,
                helpText: actionTitle,
                action: onPrimaryAction
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var actionIcon: String {
        switch job.state {
        case .completed: return "info.circle"
        case .downloading, .queued, .probing: return "pause.fill"
        default: return "play.fill"
        }
    }

    private var actionTitle: String {
        switch job.state {
        case .completed: return "文件信息"
        case .downloading, .queued, .probing: return "暂停"
        default: return "继续"
        }
    }
}

private struct TactileRowActionButton: View {
    let iconName: String
    let helpText: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var pulseScale: CGFloat = 1.0
    @State private var pulseOpacity: Double = 0.0

    var body: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            triggerPulse()
            action()
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: iconName)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(TactileCircleButtonStyle(isHovering: isHovering, reduceMotion: reduceMotion))
        .overlay {
            if !reduceMotion {
                Circle()
                    .stroke(Color.accentColor, lineWidth: 1.5)
                    .scaleEffect(pulseScale)
                    .opacity(pulseOpacity)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private func triggerPulse() {
        guard !reduceMotion else { return }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            pulseScale = 0.92
            pulseOpacity = 0.55
        }
        withAnimation(.easeOut(duration: 0.36)) {
            pulseScale = 1.55
            pulseOpacity = 0.0
        }
    }
}

private struct TactileCircleButtonStyle: ButtonStyle {
    let isHovering: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .foregroundStyle(isPressed ? Color.accentColor : Color.primary)
            .background(
                Circle()
                    .fill(backgroundFill(isPressed: isPressed))
            )
            .overlay(
                Circle()
                    .stroke(borderStroke(isPressed: isPressed), lineWidth: 1)
            )
            .scaleEffect(!reduceMotion && isPressed ? 0.86 : 1.0)
            .opacity(reduceMotion && isPressed ? 0.65 : 1.0)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.58),
                value: isPressed
            )
    }

    private func backgroundFill(isPressed: Bool) -> Color {
        if isPressed {
            return Color.accentColor.opacity(0.20)
        }
        return Color.primary.opacity(isHovering ? 0.13 : 0.06)
    }

    private func borderStroke(isPressed: Bool) -> Color {
        if isPressed {
            return Color.accentColor.opacity(0.50)
        }
        return Color.primary.opacity(isHovering ? 0.18 : 0.0)
    }
}

private struct FileBadgeView: View {
    let category: FileCategory
    let ext: String

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(badgeColor.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(badgeColor.opacity(0.3), lineWidth: 1)
                )
            VStack(spacing: 2) {
                Image(systemName: category.iconName)
                    .font(.system(size: 14))
                    .foregroundStyle(badgeColor)
                Text(ext)
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(badgeColor)
            }
            .padding(.bottom, 4)
        }
        .frame(width: 34, height: 40)
    }

    private var badgeColor: Color {
        switch category {
        case .model: return .purple
        case .app: return .blue
        case .video: return .pink
        case .archive: return .orange
        case .other: return .gray
        }
    }
}
