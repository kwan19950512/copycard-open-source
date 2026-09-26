import SwiftUI
import CopyCore

struct TransferPreview: View {
    let job: TransferJob
    @ObservedObject var app: AppModel
    @State private var showPaths = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(app.snapshot.jobs.contains(where: { $0.id == job.id }) ? "更换目标预览 · 尚未应用" : "拷贝预览 · 尚未加入队列", systemImage: "doc.on.doc").font(.headline)
                Spacer()
                Button("取消预览", role: .cancel) { app.cancelDraft() }
                    .keyboardShortcut(.cancelAction).disabled(app.acceptingDraft)
            }
            HStack(alignment: .top) {
                TransferRouteView(job: job)
            }
            HStack {
                Text("\(job.manifest.fileCount) 个文件 · \(bytesLabel(job.manifest.totalBytes))").bold()
                Text(job.algorithm == .xxh64 ? "XXH64BE · 完整校验" : "MD5 · 完整校验").foregroundStyle(.secondary)
                Spacer()
                Button("更换目标…") { app.changeDraftDestination() }.disabled(app.preparing || app.acceptingDraft)
            }.font(.callout)
            if let check = app.draftPreflight {
                Text("即时可用 \(bytesLabel(check.immediateFree)) · 系统含可清理空间容量 \(bytesLabel(check.importantCapacity))（未按已释放计算）").font(.caption).foregroundStyle(.secondary)
                Text("计入队列后预计剩余 \(bytesLabel(check.projectedFree)) · 含至少 64 MiB 空间余量").font(.caption).foregroundStyle(.secondary)
                if !check.blockers.isEmpty { Text(check.blockers.joined(separator: "；")).font(.callout).foregroundStyle(.red).lineLimit(3) }
                if !check.conflicts.isEmpty { Text("\(check.conflicts.count) 项同名文件会先完整校验；内容不同则留待处理。").font(.caption).foregroundStyle(.orange) }
            } else { ProgressView("正在检查空间和路径…").controlSize(.small) }
            DisclosureGroup("查看最终目录（保留所选文件夹的外层名称）", isExpanded: $showPaths) {
                ScrollView { LazyVStack(alignment: .leading) { ForEach(job.manifest.entries) { Text($0.relativePath).font(.caption).textSelection(.enabled) } } }.frame(maxHeight: 110)
            }
            HStack {
                if app.snapshot.jobs.contains(where: { $0.id == job.id }) { Text("更换整个任务的目标；原目标中已拷贝的文件保留。新目标会重新复制整批内容。").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("加入队列，稍后开始") { app.acceptDraft(start: false) }.disabled(app.draftPreflight?.canStart != true || app.preparing || app.acceptingDraft)
                Button("开始拷贝并校验") { app.acceptDraft(start: true) }.buttonStyle(.borderedProminent).disabled(app.draftPreflight?.canStart != true || app.preparing || app.acceptingDraft)
            }
        }.padding(14).background(Color.accentColor.opacity(0.055))
    }
}
