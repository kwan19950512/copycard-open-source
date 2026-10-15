import SwiftUI

struct CopyShelfView: View {
    @ObservedObject var app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { app.shelfExpanded.toggle() } label: {
                    Label("待拷贝 \(app.copiedSources.count) 个来源 · \(app.copiedStatisticsFailed ? "无法统计容量，请预览检查" : bytesLabel(app.copiedBytes))", systemImage: "square.stack.3d.up")
                        .font(.callout.weight(.medium)).lineLimit(1)
                }.buttonStyle(.plain).help("来源会累积，不会被下一次复制替换；点击展开清单")
                Spacer()
                Text("打开目标后粘贴，先预览再执行").font(.caption).foregroundStyle(.secondary)
                Button("清空") { app.clearCopiedSelection() }.disabled(app.acceptingDraft)
            }.padding(.horizontal, 16).padding(.vertical, 10)
            if app.shelfExpanded {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(app.copiedSources, id: \.self) { url in
                            HStack {
                                Image(systemName: "folder").foregroundStyle(.secondary)
                                Text(url.path).font(.caption).lineLimit(1).truncationMode(.middle).help(url.path)
                                Spacer()
                                Button { app.removeCopiedSource(url) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).help("从待拷贝清单移除，不删除原文件").disabled(app.acceptingDraft)
                            }
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 10)
                }.frame(height: min(100, CGFloat(app.copiedSources.count) * 24 + 10))
            }
        }.background(.thinMaterial).overlay(alignment: .bottom) { Divider() }
    }
}
