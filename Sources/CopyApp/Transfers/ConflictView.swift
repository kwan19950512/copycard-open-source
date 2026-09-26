import SwiftUI
import CopyCore

struct ConflictView: View {
    let job: TransferJob
    var body: some View {
        let problems = job.manifest.entries.filter { entry in job.results[entry.id].map { !$0.status.verified } ?? false }
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("待处理文件 \(problems.count) 项").font(.caption.bold())
                ForEach(problems) { entry in
                    Text("\(entry.relativePath)：\(job.results[entry.id]?.message ?? "未完成")").font(.caption).textSelection(.enabled)
                }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.07))
        }
    }
}
