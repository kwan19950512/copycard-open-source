import SwiftUI
import CopyCore

struct TaskQueueView: View {
    @ObservedObject var app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { app.queueExpanded.toggle() } label: {
                    Label(app.snapshot.jobs.isEmpty ? "暂无任务" : "\(app.snapshot.jobs.filter { $0.state == .running }.count) 项进行中 · \(app.snapshot.jobs.filter { $0.state == .pending || $0.state == .queued }.count) 项待开始", systemImage: app.queueExpanded ? "chevron.down" : "chevron.up")
                }.buttonStyle(.plain)
                Spacer()
                if !app.snapshot.jobs.isEmpty {
                    Button("开始所有待开始任务") { app.startJobs(app.snapshot.jobs.filter { $0.state == .pending }.map(\.id)) }
                        .disabled(!app.snapshot.jobs.contains { $0.state == .pending })
                }
                Text("每次复制都完整校验").font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.bar)
            if let error = app.snapshot.persistenceError { Text(error).foregroundStyle(.red).padding(8) }
            if app.queueExpanded {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(app.snapshot.jobs) { job in
                            TaskRow(job: job, progress: app.snapshot.progress[job.id], app: app)
                        }
                    }.padding(10)
                }.frame(minHeight: 150, maxHeight: 310)
            }
        }
    }
}

private struct TaskRow: View {
    let job: TransferJob
    let progress: CopyProgress?
    @ObservedObject var app: AppModel
    @State private var expanded = false
    @State private var sampleDate = Date()
    @State private var sampleBytes: Int64 = 0
    @State private var sampleKey = ""
    @State private var rate: Double = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: job.state == .completed ? "checkmark.circle.fill" : (job.state == .needsAttention ? "exclamationmark.triangle" : "doc.on.doc"))
                    .foregroundStyle(job.state == .completed ? Color.green : .accentColor)
                Text(job.state.label).fontWeight(.semibold)
                Text("\(job.manifest.fileCount) 个文件 · \(bytesLabel(job.manifest.totalBytes))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if job.state == .running || job.state == .queued {
                    Button("暂停") { app.perform { try await $0.pause(id: job.id) } }
                } else if job.state != .completed && job.state != .cancelled {
                    Button(job.state == .pending ? "开始" : "继续 / 重试") { app.startJobs([job.id]) }
                }
                if job.state != .completed && job.state != .cancelled {
                    Button("取消任务", role: .cancel) { app.perform { try await $0.cancel(id: job.id) } }
                        .help("停止此任务，保留已经写入的文件")
                }
                Button(expanded ? "收起" : "详情") { expanded.toggle() }
            }
            TransferRouteView(job: job)
            if let progress {
                ProgressView(value: progress.jobWorkCompleted, total: max(1, progress.jobWorkTotal))
                Text("本次已校验 \(progress.verifiedFiles) / \(progress.totalFiles) 个文件 · \(job.problemCount) 项待处理").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("\(progress.phase.label)：\(progress.relativePath)").lineLimit(1)
                    Spacer()
                    Text("\(bytesLabel(progress.bytes)) / \(bytesLabel(progress.total))")
                    Text(rate > 0 ? "\(bytesLabel(Int64(rate)))/秒 · 全任务粗估 \(max(1, Int(ceil(max(0, progress.jobWorkTotal - progress.jobWorkCompleted) / rate)))) 秒" : "正在估算速度…")
                }.font(.caption).foregroundStyle(.secondary)
            }
            if job.state == .completed {
                Text("\(job.completionLabel) · 新增 \(job.results.values.filter { $0.status == .copiedVerified }.count) · 已有文件校验通过 \(job.results.values.filter { $0.status == .existingVerified }.count)").font(.caption).foregroundStyle(.green)
            }
            if job.excludedCount > 0 {
                Text("另有 \(job.excludedCount) 项明确排除，未复制、未校验；详见报告。").font(.callout).foregroundStyle(.orange)
                if expanded { ForEach(job.excludedEntries ?? []) { entry in Text(entry.relativePath).font(.caption).textSelection(.enabled) } }
            }
            if let message = job.message { Text(message).font(.caption).foregroundStyle(.orange) }
            if job.reportStatus == .failed { Text("素材结果已保留，但报告未保存：\(job.reportMessage ?? "")").font(.caption).foregroundStyle(.orange) }
            if expanded {
                Text("来源：" + job.manifest.selections.map { $0.root.path }.joined(separator: "、")).font(.caption).textSelection(.enabled)
                HStack {
                    Button("打开目标文件夹") { NSWorkspace.shared.open(job.destination) }
                    if let report = job.reportPaths.first { Button("查看报告") { NSWorkspace.shared.open(report) } }
                    Button("补存报告") { app.perform { try await $0.regenerateReport(id: job.id) } }.disabled(job.state == .running)
                    if job.state != .running && job.state != .completed { Button("更换整批目标…") { app.reviewDestination(job) } }
                    Button("优先排队") {
                        let ids = [job.id] + app.snapshot.jobs.filter { $0.id != job.id }.map(\.id)
                        app.perform { try await $0.reorder(ids: ids) }
                    }.disabled(job.state == .running)
                }.controlSize(.small)
                ConflictView(job: job)
            }
        }.padding(12).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
        .onChange(of: progress?.bytes) { _, bytes in
            guard let progress, let bytes else { return }
            let key = progress.phase.rawValue + progress.relativePath
            let elapsed = Date().timeIntervalSince(sampleDate)
            if key == sampleKey && elapsed > 0.2 && bytes >= sampleBytes { rate = Double(bytes - sampleBytes) / elapsed; sampleDate = Date(); sampleBytes = bytes }
            else if key != sampleKey { sampleKey = key; sampleDate = Date(); sampleBytes = bytes; rate = 0 }
        }
    }
}

extension JobState {
    var label: String {
        switch self { case .pending: return "待开始"; case .queued: return "排队中"; case .running: return "进行中"; case .paused: return "已暂停"; case .cancelled: return "已取消（文件保留）"; case .needsAttention: return "部分完成 / 待处理"; case .completed: return "校验通过" }
    }
}
extension TransferPhase {
    var label: String { switch self { case .copying: return "正在复制"; case .verifying: return "正在读回校验"; case .checkingExisting: return "正在核对已有文件" } }
}
