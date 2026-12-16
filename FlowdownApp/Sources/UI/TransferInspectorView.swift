import SwiftUI

struct TransferInspectorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        @Bindable var state = appState

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(sectionTitle)
                    .font(.headline)
                Spacer()
                if appState.selectedJob != nil {
                    Picker("", selection: $state.inspectorTab) {
                        Text("速度").tag(0)
                        Text("分段").tag(1)
                        Text("信息").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
            }

            if let job = appState.selectedJob {
                switch appState.inspectorTab {
                case 0:
                    speedPane(job)
                case 1:
                    segmentsPane(job)
                default:
                    infoPane(job)
                }
            } else {
                Text("选择一个下载任务查看实时速度、分段位图和文件详情。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 130, alignment: .center)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.bar))
    }

    private var sectionTitle: String {
        guard appState.selectedJob != nil else { return "未选择任务" }
        switch appState.inspectorTab {
        case 0: return "传输速度"
        case 1: return "分段进度"
        default: return "文件信息"
        }
    }

    private func summaryBar(_ job: DownloadJob) -> some View {
        HStack {
            if let total = job.totalBytes {
                Text("\(ByteFormatting.formatBytes(job.completedBytes)) / \(ByteFormatting.formatBytes(total))")
            } else {
                Text("已收 \(ByteFormatting.formatBytes(job.completedBytes))")
            }
            Spacer()
            Label(
                job.state == .downloading ? "\(job.connections) 路连接中（上限 \(job.maxConnections)）" : "并发上限 \(job.maxConnections) 路",
                systemImage: "arrow.triangle.branch"
            )
            .foregroundStyle(job.state == .downloading ? Color.accentColor : Color.secondary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private func speedPane(_ job: DownloadJob) -> some View {
        VStack(spacing: 8) {
            summaryBar(job)
            SpeedChartView(samples: job.speedHistory)
                .frame(height: 98)
            HStack {
                Text("60 秒前")
                Spacer()
                let peak = job.speedHistory.max() ?? 0
                let current = job.state == .downloading ? job.speedBytesPerSec / 1_000_000.0 : 0
                Text(String(format: "峰值 %.1f MB/s · 当前 %.1f MB/s", peak, current))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    /// Honest 2-state 256-cell bitfield view (completed / pending) matching aria2 RPC capabilities
    private func segmentsPane(_ job: DownloadJob) -> some View {
        let cells = BitfieldMapper.mapToCells(bitfieldHex: job.bitfieldHex, progressFallback: job.progress)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 64)

        return VStack(spacing: 10) {
            summaryBar(job)
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(0..<cells.count, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(cells[idx] ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(height: 15)
                }
            }
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.accentColor).frame(width: 8, height: 8)
                    Text("已完成")
                }
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.12)).frame(width: 8, height: 8)
                    Text("待下载")
                }
                Spacer()
                Text("256 格位图聚合（aria2 bitfield）")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func infoPane(_ job: DownloadJob) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("文件名").foregroundStyle(.secondary)
                Text(job.fileName).textSelection(.enabled)
            }
            GridRow {
                Text("来源").foregroundStyle(.secondary)
                Text(job.urlString).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            if let repoID = job.repoID {
                GridRow {
                    Text("HF 仓库").foregroundStyle(.secondary)
                    Text(repoID).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            if let commit = job.revisionCommit {
                GridRow {
                    Text("固定提交").foregroundStyle(.secondary)
                    Text(commit).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            if let groupStatus = appState.shardGroupStatus(for: job) {
                GridRow {
                    Text("分片组").foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        if groupStatus.isFullyVerifiedReady {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        }
                        Text("\(groupStatus.groupName)（\(groupStatus.summaryText)）")
                            .foregroundStyle(groupStatus.isFullyVerifiedReady ? Color.green : Color.primary)
                            .monospacedDigit()
                    }
                }
            }
            GridRow {
                Text("状态").foregroundStyle(.secondary)
                Text("\(job.state.displayLabel) · \(ByteFormatting.formatBytes(job.completedBytes)) / \(job.totalBytes.map(ByteFormatting.formatBytes) ?? "未知")")
                    .monospacedDigit()
            }
            GridRow {
                Text("保存位置").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(job.destinationDirectory).lineLimit(1).truncationMode(.middle)
                    Button("在 Finder 中显示") {
                        appState.revealInFinder(job)
                    }
                    .buttonStyle(.link)
                }
            }
            GridRow {
                Text("SHA-256").foregroundStyle(.secondary)
                if let sha = job.expectedSHA256 {
                    HStack(spacing: 6) {
                        if job.verifiedAt != nil {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        }
                        Text(sha).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                } else {
                    Text("下载完成后自动计算").foregroundStyle(.secondary)
                }
            }
            if let err = job.lastError, !err.isEmpty {
                GridRow {
                    Text("错误信息").foregroundStyle(.secondary)
                    Text(err).foregroundStyle(.red)
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
    }
}

private struct SpeedChartView: View {
    let samples: [Double]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let maxVal = max(1.0, (samples.max() ?? 0) * 1.18)
            let count = max(2, samples.count)

            ZStack {
                // Horizontal dashed guide lines
                Path { path in
                    for frac in [0.15, 0.45, 0.75, 0.98] {
                        let y = h * frac
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                // Area gradient
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h))
                    for (i, v) in samples.enumerated() {
                        let x = w * CGFloat(i) / CGFloat(count - 1)
                        let y = h - (h * 0.92 * CGFloat(v / maxVal))
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Stroke line
                Path { path in
                    for (i, v) in samples.enumerated() {
                        let x = w * CGFloat(i) / CGFloat(count - 1)
                        let y = h - (h * 0.92 * CGFloat(v / maxVal))
                        if i == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
