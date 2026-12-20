import SwiftUI
import CopyCore

struct TaskQueueView: View {
    @ObservedObject var app: AppModel
    var maxListHeight: CGFloat = 310
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var idleStatus: (text: String, tint: Color) {
        let jobs = app.snapshot.jobs
        if jobs.contains(where: { $0.state == .needsAttention }) { return ("需要处理", .red) }
        if jobs.contains(where: { $0.state == .running || $0.state == .queued }) { return ("进行中", .blue) }
        if jobs.contains(where: { $0.state == .completed && $0.excludedCount > 0 }) { return ("有跳过项", .orange) }
        if jobs.contains(where: { $0.state == .paused }) { return ("已暂停", .orange) }
        if jobs.contains(where: { $0.state == .pending }) { return ("待开始", .orange) }
        if jobs.contains(where: { $0.state == .cancelled }) { return ("有已取消任务", .secondary) }
        return jobs.isEmpty ? ("暂无任务", .secondary) : ("全部通过", .green)
    }
    private var summary: String {
        let jobs = app.snapshot.jobs
        guard !jobs.isEmpty else { return "暂无任务" }
        let running = jobs.filter { $0.state == .running }.count
        let waiting = jobs.filter { $0.state == .pending || $0.state == .queued }.count
        let pending = jobs.filter { [.paused, .needsAttention].contains($0.state) }.count
        if running > 0 || waiting > 0 {
            return "\(running) 项进行中 · \(waiting) 项待开始" + (pending > 0 ? " · \(pending) 项待处理" : "")
        }
        if pending > 0 { return "\(pending) 项待处理" }
        return "\(jobs.count) 项任务"
    }
    var body: some View {
        let overview = QueueOverview(app.snapshot)
        let expanded = app.queueExpanded && !app.snapshot.jobs.isEmpty
        let idle = idleStatus
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { app.queueExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: reduceMotion ? (expanded ? "chevron.down" : "chevron.up") : "chevron.up")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(reduceMotion ? 0 : (expanded ? 180 : 0)))
                        Text(summary)
                    }
                }.buttonStyle(.plain).disabled(app.snapshot.jobs.isEmpty)
                    .help(expanded ? "收起任务列表" : "展开任务列表")
                Spacer()
                if !app.snapshot.jobs.isEmpty {
                    Text(idle.text).font(.caption.weight(.medium)).foregroundStyle(idle.tint)
                }
                if !expanded && !app.snapshot.jobs.isEmpty {
                    let hasPendingWork = app.snapshot.jobs.contains { [.running, .queued, .pending, .paused, .needsAttention].contains($0.state) }
                    if hasPendingWork {
                        ProgressView(value: overview.fraction).frame(minWidth: 70, idealWidth: 120, maxWidth: 150)
                            .animation(Motion.optional(Motion.progress, reduceMotion: reduceMotion), value: overview.fraction)
                        if overview.activeCount > 0 {
                            Text("\(Int(overview.fraction * 100))% · \(overview.phase?.label ?? "准备中")")
                                .font(.caption).lineLimit(1)
                        }
                        if overview.bytesPerSecond > 0 { Text("\(bytesLabel(Int64(overview.bytesPerSecond)))/秒").font(.caption.monospacedDigit()) }
                    }
                }
                if overview.waitingCount > 0 {
                    Button("开始所有待开始任务") { app.startJobs(app.snapshot.jobs.filter { $0.state == .pending }.map(\.id)) }
                        .disabled(!app.snapshot.jobs.contains { $0.state == .pending })
                        .help("开始所有待开始任务（⌘↩）")
                }
            }.padding(.horizontal, 16).padding(.vertical, 10).background(Color(red: 0.055, green: 0.085, blue: 0.14))
            if let error = app.snapshot.persistenceError { Text(error).foregroundStyle(.red).padding(8) }
            if expanded {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(TransferJob.displayOrder(app.snapshot.jobs)) { job in
                            TaskRow(job: job, progress: app.snapshot.progress[job.id], app: app)
                                .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
                        }
                    }.padding(10)
                }.frame(minHeight: min(130, maxListHeight), maxHeight: maxListHeight)
                    .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
            }
        }.background(Color(red: 0.045, green: 0.075, blue: 0.12))
            .clipped()
            .animation(Motion.resolve(Motion.panel, reduceMotion: reduceMotion), value: app.queueExpanded)
            .animation(Motion.resolve(Motion.cardReorder, reduceMotion: reduceMotion), value: app.snapshot.jobs.map(\.id))
            .animation(Motion.resolve(Motion.micro, reduceMotion: reduceMotion), value: expanded)
            .onChange(of: app.snapshot.jobs.isEmpty) { _, empty in if empty { app.queueExpanded = false } }
    }
}

private struct TaskRow: View {
    let job: TransferJob
    let progress: CopyProgress?
    @ObservedObject var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private var skippedOnly: Bool { job.state == .completed && job.excludedCount > 0 }
    private var tint: Color {
        if skippedOnly { return .orange }
        switch job.state { case .completed: return .green; case .needsAttention: return .red; case .paused: return .orange; case .running, .queued: return .blue; default: return .gray }
    }
    private var title: String {
        if skippedOnly { return "已完成（跳过 \(job.excludedCount) 项）" }
        return job.state.label
    }
    private var icon: String {
        if job.state == .completed { return skippedOnly ? "minus.circle.fill" : "checkmark.circle.fill" }
        if job.state == .needsAttention { return "exclamationmark.triangle.fill" }
        if job.state == .paused { return "pause.circle.fill" }
        if job.state == .running || job.state == .queued { return "arrow.triangle.2.circlepath" }
        if job.state == .cancelled { return "xmark.circle" }
        return "doc.on.doc"
    }
    private var canTrustRecord: Bool {
        job.state == .paused && job.manifest.entries.allSatisfy { job.confirmedResult(for: $0.id)?.status.verified == true }
    }
    private var hasConflicts: Bool { job.results.values.contains { $0.status == .conflict } }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(tint)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(title).fontWeight(.semibold).lineLimit(1)
                Text("\(job.manifest.fileCount) 个文件 · \(bytesLabel(job.manifest.totalBytes))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                controls
                Button(expanded ? "收起" : "详情") { expanded.toggle() }.buttonStyle(NavyActionStyle())
            }
            CompactRouteView(job: job)
            if job.state == .queued && !app.startingJobIDs.contains(job.id) {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("排队等待前面的任务完成").font(.callout) }
            }
            if let date = job.historicalEndDate {
                Text("\(job.state == .completed ? "完成于" : "结束于") \(AppTime.minute(date))\(job.endedAt == nil ? "（历史记录）" : "")")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let progress, job.state == .running || job.state == .queued || job.state == .paused {
                ProgressView(value: min(progress.jobWorkCompleted, max(1, progress.jobWorkTotal) * 0.99), total: max(1, progress.jobWorkTotal))
                    .animation(Motion.optional(Motion.progress, reduceMotion: reduceMotion), value: progress.jobWorkCompleted)
                HStack(spacing: 8) {
                    Text("\(progress.phase.label) · \(progress.relativePath)").lineLimit(1)
                    Spacer()
                    Text("已校验 \(progress.verifiedFiles) / \(progress.totalFiles)").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text("\(bytesLabel(progress.bytes)) / \(bytesLabel(progress.total))").monospacedDigit()
                    Spacer()
                    Text(progress.workBytesPerSecond > 0 ? "\(bytesLabel(Int64(progress.workBytesPerSecond)))/秒 · \(AppTime.remaining(progress.estimatedSecondsRemaining))" : "正在采样速度…")
                        .font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(.primary)
                }.font(.caption).foregroundStyle(.secondary)
            }
            if job.state == .completed, skippedOnly {
                Label(job.completionLabel, systemImage: "minus.circle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
            }
            if job.state == .running, progress == nil, let message = job.message, message.hasPrefix("正在检查") {
                HStack { ProgressView().controlSize(.small); Text(message).font(.callout) }
            } else if let message = job.message {
                Text(message).font(.caption).foregroundStyle(job.state == .completed ? (skippedOnly ? .orange : .green) : .orange)
            }
            if job.state == .cancelled, job.adoptsSourceAdditions != false {
                Button("重新扫描并继续") { app.rescanAndContinue(job) }.disabled(app.preparing || app.acceptingDraft)
            }
            if job.reportStatus == .failed { Text("素材结果已保留，但报告未保存：\(job.reportMessage ?? "")").font(.caption).foregroundStyle(.orange) }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text("来源：" + job.manifest.selections.map { $0.root.path }.joined(separator: "、")).font(.caption).textSelection(.enabled)
                    Text("目标：" + job.destination.path).font(.caption).textSelection(.enabled)
                    let files = job.manifest.entries.filter { $0.kind == .file }
                    let added = files.filter { job.confirmedResult(for: $0.id)?.status == .copiedVerified }.count
                    let existing = files.filter { job.confirmedResult(for: $0.id)?.status == .existingVerified }.count
                    let problem = files.filter { entry in job.confirmedResult(for: entry.id).map { !$0.status.verified } ?? false }.count
                    let notProcessed = files.filter { job.confirmedResult(for: $0.id) == nil }.count
                    Text("新增并校验 \(added) · 已有文件校验 \(existing) · 待处理 \(problem) · 尚未处理 \(notProcessed) · 跳过 \(job.excludedCount)").font(.caption)
                    if let date = job.lastQuickVerificationAt {
                        Text("最近快速复核：\(AppTime.minute(date))（只查存在和大小）").font(.caption).foregroundStyle(.secondary)
                    }
                    let timeWarnings = job.results.values.filter { $0.status == .existingVerified && $0.message != nil }.count
                    if timeWarnings > 0 {
                        Text("\(timeWarnings) 个已有文件内容一致，但时间不同或无法核实；已有时间未改动。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if job.state == .pending {
                        HStack(spacing: 8) {
                            Text("校验算法").font(.caption)
                            Picker("", selection: Binding(get: { job.algorithm }, set: { app.setJobAlgorithm(job, $0) })) {
                                Text("XXH64BE").tag(HashAlgorithm.xxh64)
                                Text("MD5").tag(HashAlgorithm.md5)
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 180)
                            Text("开始前仍可切换").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ConflictView(job: job, app: app)
                    if let excluded = job.excludedEntries, !excluded.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已跳过 \(excluded.count) 项（未复制、未校验）").font(.caption.bold()).foregroundStyle(.orange)
                            ForEach(excluded) { entry in Text(entry.relativePath).font(.caption2).textSelection(.enabled) }
                        }
                    }
                    ForEach(job.manifest.entries.filter { job.confirmedResult(for: $0.id)?.status == .existingVerified && job.confirmedResult(for: $0.id)?.message != nil }) { entry in
                        Text("\(entry.relativePath)：\(job.results[entry.id]?.message ?? "")")
                            .font(.caption).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            .contextMenu {
                                Button("在访达查看来源") { NSWorkspace.shared.activateFileViewerSelecting([entry.sourceURL]) }
                                Button("在访达查看目标") { NSWorkspace.shared.activateFileViewerSelecting([job.destination.appendingPathComponent(entry.relativePath)]) }
                            }
                    }
                }
                .transition(Motion.slideIn(.top, reduceMotion: reduceMotion))
            }
        }.padding(14).background(Color(red: 0.065, green: 0.10, blue: 0.16), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.08)).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.35)))
            .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: expanded)
            .animation(Motion.resolve(Motion.selection, reduceMotion: reduceMotion), value: job.state)
            .animation(Motion.resolve(Motion.selection, reduceMotion: reduceMotion), value: skippedOnly)
            .contextMenu {
                if app.startingJobIDs.contains(job.id) || job.state == .running || job.state == .queued { Button("暂停") { app.pauseJob(job.id) } }
                if job.state != .completed && job.state != .cancelled { Button("取消任务（保留文件）") { app.cancelJob(job.id) } }
                Divider()
                ForEach(job.manifest.selections, id: \.root) { source in
                    Button("打开来源：" + source.root.lastPathComponent) {
                        let directory = job.manifest.entries.contains { $0.sourceURL == source.root && $0.kind == .directory }
                        if directory || !source.includeRoot { NSWorkspace.shared.open(source.root) }
                        else { NSWorkspace.shared.activateFileViewerSelecting([source.root]) }
                    }
                }
                Button("在访达打开目标文件夹") { NSWorkspace.shared.open(job.destination) }
                Button("清除任务（仅记录）") { app.perform { try await $0.clearTask(id: job.id) } }
                    .disabled(job.state == .running || job.state == .queued)
                if let report = job.reportPaths.first { Button("查看报告") { NSWorkspace.shared.open(report) } }
                Button("补存报告") { app.perform { try await $0.regenerateReport(id: job.id) } }.disabled(job.state == .running)
                if job.state != .running && job.state != .completed { Button("更换整批目标…") { app.reviewDestination(job) } }
                Button("优先排队") {
                    let ids = [job.id] + app.snapshot.jobs.filter { $0.id != job.id }.map(\.id)
                    app.perform { try await $0.reorder(ids: ids) }
                }.disabled(job.state == .running)
            }
    }

    @ViewBuilder private var controls: some View {
        if app.startingJobIDs.contains(job.id) {
            ProgressView().controlSize(.small)
            Text(app.pendingStartInterruptions[job.id] == .cancelled ? "正在取消…" : (app.pendingStartInterruptions[job.id] == .paused ? "正在暂停…" : "正在启动…")).font(.caption)
            Button("暂停") { app.pauseJob(job.id) }.buttonStyle(NavyActionStyle())
        } else if job.state == .pending {
            Button("开始拷贝") { app.startJobs([job.id]) }.buttonStyle(NavyActionStyle(primary: true))
        } else if job.state == .running || job.state == .queued {
            Button("暂停") { app.pauseJob(job.id) }.buttonStyle(NavyActionStyle())
        } else if job.state == .paused || job.state == .needsAttention {
            Button("继续") { app.resumeJob(job, skipVerified: true) }
                .buttonStyle(NavyActionStyle(primary: true))
                .disabled(app.preparing || app.acceptingDraft)
                .help("继续未完成文件；已完成的文件只检查存在与大小")
            Menu {
                Button("重新完整校验全部文件") { app.resumeJob(job, skipVerified: false) }
                if canTrustRecord { Button("沿用上次校验记录完成") { app.finishJobNow(job) } }
                if job.adoptsSourceAdditions != false { Button("重新扫描并继续") { app.rescanAndContinue(job) } }
                if hasConflicts {
                    Divider()
                    Button("忽略同名冲突并完成") { app.resolveConflicts(job) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help("更多继续方式")
                .disabled(app.preparing || app.acceptingDraft)
        } else if job.state == .completed {
            Menu {
                Button("快速复核（只查存在和大小）") { app.quickCheckJob(job) }
                Button("全量重新校验全部文件") { app.reverifyJob(job) }
            } label: { Label("复核", systemImage: "checkmark.shield") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("可选：快速或全量二次复核；第一次复制已经完整校验")
                .disabled(app.preparing || app.acceptingDraft)
        }
    }
}

extension JobState {
    var label: String {
        switch self { case .pending: return "待开始"; case .queued: return "排队中"; case .running: return "进行中"; case .paused: return "已暂停"; case .cancelled: return "已取消（文件保留）"; case .needsAttention: return "未完成 · 需处理"; case .completed: return "已完整校验" }
    }
}
extension TransferPhase {
    var label: String { switch self { case .copying: return "正在复制"; case .verifying: return "正在读回校验"; case .checkingExisting: return "正在核对已有文件" } }
}
