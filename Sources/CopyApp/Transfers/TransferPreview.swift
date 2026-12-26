import SwiftUI
import CopyCore

struct TransferPreview: View {
    let job: TransferJob
    @ObservedObject var app: AppModel
    var compact: Bool = false
    @State private var showPaths = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    private var canStart: Bool { app.draftPreflight?.canStart == true && !app.preparing && !app.acceptingDraft }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(app.snapshot.jobs.contains(where: { $0.id == job.id }) ? "更换目标预览" : "拷贝预览", systemImage: "doc.on.doc").font(.headline)
                Spacer()
                Button("取消", role: .cancel) { app.cancelDraft() }
                    .keyboardShortcut(.cancelAction).disabled(app.acceptingDraft)
                    .help("收起预览，不清空待拷贝选择")
            }
            if compact {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(app.draftJobs) { candidate in
                            HStack {
                                CompactRouteView(job: candidate)
                                Spacer(minLength: 8)
                                if app.draftJobs.count > 1 { Button("更换目标…") { app.changeDraftDestination(jobID: candidate.id) }.disabled(app.preparing || app.acceptingDraft) }
                            }
                        }
                    }
                }
                .frame(height: max(30, min(96, CGFloat(max(1, app.draftJobs.count)) * 28)))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(app.draftJobs) { candidate in
                            HStack {
                                TransferRouteView(job: candidate, showPaths: app.draftJobs.count == 1)
                                if app.draftJobs.count > 1 { Button("更换目标…") { app.changeDraftDestination(jobID: candidate.id) }.disabled(app.preparing || app.acceptingDraft) }
                            }
                        }
                    }
                }.frame(height: app.draftJobs.count == 1 ? 92 : min(170, CGFloat(app.draftJobs.count) * 75))
            }
            HStack(spacing: 12) {
                Text("\(app.draftJobs.reduce(0) { $0 + $1.manifest.fileCount }) 个文件 · \(bytesLabel(app.draftJobs.reduce(Int64(0)) { $0 + $1.manifest.totalBytes }))").bold()
                Menu {
                    Picker("校验算法", selection: Binding(get: { job.algorithm }, set: { app.setDraftAlgorithm($0) })) {
                        Text("XXH64BE（默认）").tag(HashAlgorithm.xxh64)
                        Text("MD5").tag(HashAlgorithm.md5)
                    }
                } label: {
                    Label(job.algorithm == .xxh64 ? "XXH64BE 校验" : "MD5 校验", systemImage: "checkmark.shield")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("完整读回校验始终开启；仅在开始前可切换算法")
                Spacer()
                Button("更换目标…") { app.changeDraftDestination() }.disabled(app.preparing || app.acceptingDraft)
            }.font(.callout)
            if let check = app.draftPreflight {
                ForEach(app.draftChecks.keys.sorted(by: { $0.path < $1.path }), id: \.self) { destination in
                    if let value = app.draftChecks[destination] {
                        SpaceStatusView(check: check, value: value, destination: destination, app: app, reduceMotion: reduceMotion)
                    }
                }
                if !check.blockers.isEmpty {
                    ScrollView { Text(check.blockers.joined(separator: "\n")).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 64)
                }
                if app.draftChecks.isEmpty {
                    Button("重新检查") { app.recheckDraftSpace() }.disabled(app.preparing || app.acceptingDraft)
                }
                if !check.conflicts.isEmpty {
                    Text("\(check.conflicts.count) 项同名文件会先核对；内容相同直接通过，内容不同会保留两份并加来源前缀，不覆盖原文件。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if app.preparing {
                ProgressView("正在检查空间和路径…").controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    Text("空间与路径检查没有完成。").font(.callout).foregroundStyle(theme.warning)
                    Button("重新检查") { app.recheckDraftSpace() }
                }
            }
            let unsupported = app.draftJobs.flatMap { $0.manifest.entries }.filter { $0.kind == .unsupported }
            if !unsupported.isEmpty {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("有 \(unsupported.count) 个快捷方式或特殊对象暂时不能复制并校验。其余普通文件可以继续。").font(.callout)
                        Text("排除不会删除来源；这些项目不会复制，也不会记为校验通过。").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("排除上述 \(unsupported.count) 项，继续其他文件") { app.excludeUnsupportedFromDraft() }
                        .disabled(app.preparing || app.acceptingDraft)
                }.padding(8).background(theme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: theme.smallRadius))
            }
            let excluded = app.draftJobs.flatMap { $0.excludedEntries ?? [] }
            if !excluded.isEmpty {
                DisclosureGroup("已由你排除 \(excluded.count) 项：未复制、未校验") {
                    ScrollView { ForEach(excluded) { entry in Text(entry.relativePath).font(.caption).frame(maxWidth: .infinity, alignment: .leading) } }.frame(maxHeight: 70)
                }.foregroundStyle(theme.warning)
            }
            DisclosureGroup("最终目录（保留所选文件夹的外层名称）", isExpanded: $showPaths) {
                ScrollView { LazyVStack(alignment: .leading) { ForEach(app.draftJobs.flatMap { $0.manifest.entries }) { Text($0.relativePath).font(.caption).textSelection(.enabled) } } }.frame(maxHeight: 100)
            }
            HStack {
                if app.acceptingDraft {
                    ProgressView().controlSize(.small)
                    Text("正在保存任务并准备启动…").font(.caption).foregroundStyle(.secondary)
                } else if app.snapshot.jobs.contains(where: { $0.id == job.id }) {
                    Text("更换整个任务的目标；原目标中已拷贝的文件保留。").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("仅加入队列，稍后开始") { app.acceptDraft(start: false) }
                        .disabled(!canStart)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("更多开始方式")
                    .disabled(!canStart)
                Button("开始拷贝并校验") { app.acceptDraft(start: true) }
                    .buttonStyle(NavyActionStyle(primary: true))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!canStart)
                    .help("开始复制并逐文件完整读回校验（⌘↩）")
            }
        }.padding(compact ? 10 : 14).background(theme.previewBackground)
            .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: app.draftPreflight?.checkedAt)
    }
}

/// Green by default with only one line; amber/red expand themselves so the user never has to calculate.
private struct SpaceStatusView: View {
    let check: PreflightResult
    let value: PreflightResult
    let destination: URL
    let app: AppModel
    let reduceMotion: Bool
    @Environment(\.appTheme) private var theme
    @State private var showDetails = false
    private var hasWarning: Bool { !value.warnings.isEmpty }
    private var blocked: Bool { value.spaceShortfall > 0 || !value.blockers.isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !blocked && !hasWarning {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success)
                    Text("\(destination.lastPathComponent) · 空间充足 · 完成后仍余 \(bytesLabel(value.projectedFree))").foregroundStyle(.secondary)
                }.font(.callout)
            } else if value.spaceShortfall > 0 {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(theme.danger)
                    Text("空间不足 · 还差 \(bytesLabel(value.spaceShortfall))（含其他任务预留与安全余量）").foregroundStyle(theme.danger).fontWeight(.semibold)
                }.font(.callout)
            } else if hasWarning {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
                    Text("空间偏紧 · " + value.warnings.joined(separator: " ")).foregroundStyle(theme.warning)
                }.font(.callout)
            }
            if blocked || hasWarning || showDetails {
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(destination.path).lineLimit(1).truncationMode(.middle)
                        Text("可用 \(bytesLabel(value.availableBytes))（与访达一致）· 即时可用 \(bytesLabel(value.immediateFree))")
                        Text("本次需写入 \(bytesLabel(value.remainingBytes)) · 其他任务预留 \(bytesLabel(value.reservedBytes)) · 安全余量 \(bytesLabel(value.safetyReserve))")
                        Text("检查于 \(AppTime.minute(value.checkedAt)) · 完成后预计剩余 \(bytesLabel(value.projectedFree))")
                        if value.spaceShortfall > 0 {
                            Text("可用空间仍差 \(bytesLabel(value.spaceShortfall))；释放目标盘空间后请重新检查。")
                                .foregroundStyle(theme.danger).fontWeight(.semibold)
                            let releasable = value.reservedTasks.filter { $0.state == .paused || $0.state == .needsAttention }
                            if !value.reservedTasks.isEmpty {
                                Text("占用预留的任务：" + value.reservedTasks.map { "\($0.name)（\($0.state.label)）" }.joined(separator: "、"))
                                if !releasable.isEmpty {
                                    Button("取消这些未完成任务以释放预留…") { app.releaseReservedTasks(value.reservedTasks) }
                                        .buttonStyle(.link)
                                        .help("已复制的文件会保留；取消后可以重新检查空间")
                                }
                            }
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                } label: {
                    Text("查看空间详情").font(.caption)
                }
            } else {
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(destination.path).lineLimit(1).truncationMode(.middle)
                        Text("可用 \(bytesLabel(value.availableBytes))（与访达一致）· 即时可用 \(bytesLabel(value.immediateFree))")
                        Text("本次需写入 \(bytesLabel(value.remainingBytes)) · 其他任务预留 \(bytesLabel(value.reservedBytes)) · 安全余量 \(bytesLabel(value.safetyReserve))")
                        Text("检查于 \(AppTime.minute(value.checkedAt)) · 完成后预计剩余 \(bytesLabel(value.projectedFree))")
                    }.font(.caption).foregroundStyle(.secondary)
                } label: { Text("空间详情").font(.caption) }
            }
            if hasWarning || blocked || value.spaceShortfall > 0 {
                HStack(spacing: 8) {
                    Button("重新检查空间") { app.recheckDraftSpace() }.disabled(app.preparing || app.acceptingDraft)
                    if value.spaceShortfall > 0 {
                        Button("打开废纸篓") { app.openTrash(for: destination) }
                            .help("打开目标盘对应的废纸篓；清理后回到本窗口会自动重新检查空间")
                    }
                }
            }
        }
    }
}
