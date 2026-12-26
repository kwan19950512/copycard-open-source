import SwiftUI
import AppKit

/// Replaces the old always-visible side shelf. Copying is a linear ⌘C → ⌘V flow, so the pending
/// selection only needs a slim strip until a destination is chosen.
struct PendingCopyStrip: View {
    @ObservedObject var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    var body: some View {
        let sources = app.copiedSources
        HStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(theme.warning)
            Text(app.copiedBatches.count == 1 ? "待拷贝 · \(app.copiedBatches[0].title)" : "待拷贝").font(.callout.weight(.semibold)).lineLimit(1)
            Text("\(sources.count) 项 · \(bytesLabel(app.copiedBytes))").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if app.copiedBatches.count > 1 {
                Menu {
                    ForEach(app.copiedBatches) { batch in
                        Button {
                            app.selectCopyBatch(batch.id)
                        } label: {
                            Label(batch.title + (app.selectedCopyBatchID == batch.id ? " · 已选" : ""),
                                  systemImage: app.selectedCopyBatchID == batch.id ? "checkmark.circle.fill" : "folder")
                        }
                        Divider()
                        Button("移除 \(batch.title)（保留文件）") { app.removeCopyBatch(batch.id) }
                    }
                } label: { Label("\(app.copiedBatches.count) 批", systemImage: "square.stack.3d.up") }
                    .fixedSize()
            }
            Spacer(minLength: 8)
            Text("到目标位置点「粘贴到这里」").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button("清空") { app.clearCopiedSelection() }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(app.preparing || app.acceptingDraft)
                .help("只清空待拷贝选择，不删除任何文件")
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(theme.queueHeader)
    }
}
