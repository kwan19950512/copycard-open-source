import SwiftUI

struct PendingCopyBadge: View {
    @Environment(\.appTheme) private var theme
    var body: some View {
        Image(systemName: "doc.on.doc.fill")
            .font(.system(size: 10, weight: .bold)).foregroundStyle(theme.skin == .projection ? Color.black.opacity(0.85) : .white)
            .padding(5).background(theme.warning, in: Circle())
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
            .help("已加入待拷贝栏，尚未提交任务")
            .accessibilityLabel("已加入待拷贝栏")
            .allowsHitTesting(false)
    }
}
