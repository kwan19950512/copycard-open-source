import SwiftUI
import AppKit

struct BrowserSortMenu: View {
    @ObservedObject var browser: BrowserModel
    var body: some View {
        Menu {
            Picker("排序方式", selection: $browser.sortKey) { ForEach(BrowserSortKey.allCases, id: \.self) { Text($0.label).tag($0) } }
            Divider()
            Picker("顺序", selection: $browser.ascending) { Text("升序").tag(true); Text("降序").tag(false) }
        } label: { Label("排序", systemImage: "arrow.up.arrow.down") }.fixedSize()
    }
}

struct FileListBrowser: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    var onNewFolder: () -> Void = {}
    @State private var sortOrder = [KeyPathComparator(\BrowserItem.name)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    var body: some View {
        let pendingPaths = app.pendingCopyPaths
        let dayTints = DayTintPalette(items: browser.items)
        ScrollViewReader { proxy in
            Table(browser.items, selection: Binding(get: { browser.selected }, set: { browser.select($0) }), sortOrder: $sortOrder) {
                TableColumn("名称", value: \.name) { item in
                    HStack(spacing: 8) {
                        Image(nsImage: SystemFileIcon.image(for: item)).resizable().scaledToFit().frame(width: 22, height: 22)
                        Text(item.name).lineLimit(1)
                        if pendingPaths.contains(item.url.standardizedFileURL.path) { PendingCopyBadge() }
                    }.frame(maxWidth: .infinity, alignment: .leading).background(dayTints.fill(for: item))
                        .animation(Motion.resolve(Motion.selection, reduceMotion: reduceMotion), value: pendingPaths.contains(item.url.standardizedFileURL.path))
                }.width(min: 140, ideal: 200)
                TableColumn("大小", value: \.sortSize) { item in
                    Text(item.sizeFailed ? "无法统计" : bytesLabel(item.measuredBytes)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).background(dayTints.fill(for: item))
                }.width(min: 70, ideal: 80)
                TableColumn("类型", value: \.kind) { item in
                    Text(item.kind).lineLimit(1).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).background(dayTints.fill(for: item))
                }.width(min: 60, ideal: 80)
                TableColumn("修改日期", value: \.sortModified) { item in
                    Text(item.modified.map(AppTime.minute) ?? "—").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).background(dayTints.fill(for: item))
                }.width(min: 110, ideal: 125)
                TableColumn("添加日期", value: \.sortAdded) { item in
                    Text(item.added.map(AppTime.minute) ?? "—").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).background(dayTints.fill(for: item))
                }.width(min: 110, ideal: 125)
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if browser.items.isEmpty {
                    if browser.loading { ProgressView("正在读取…").controlSize(.small).allowsHitTesting(false) }
                    else {
                        ContentUnavailableView("此文件夹为空", systemImage: "folder", description: Text("选择其他位置，或把文件、文件夹拖入窗口定位"))
                            .allowsHitTesting(false)
                    }
                }
            }
            .help("列表底色按修改日期分组：同一天的文件颜色相同，仅在有多个日期时显示")
            .background(theme.canvas)
            .contextMenu(forSelectionType: URL.self) { urls in
                if urls.isEmpty {
                    Button("新建文件夹") { onNewFolder() }
                    Button("粘贴到这里") { app.paste(into: browser.location) }.disabled(app.hasDraftActivity)
                    Button("在访达打开当前文件夹") { NSWorkspace.shared.open(browser.location) }
                }
                else {
                    if urls.count == 1, let url = urls.first, browser.items.first(where: { $0.url == url })?.isDirectory == true {
                        Button("在新窗口打开") { app.openWindow(location: url) }
                        Button("粘贴到此文件夹") { app.paste(into: url) }.disabled(app.hasDraftActivity)
                    }
                    if urls.count == 1, let url = urls.first { Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                    Button("复制所选") { browser.select(urls); app.copySelection(browser) }
                }
            } primaryAction: { urls in
                guard urls.count == 1, let url = urls.first else { return }
                if browser.items.first(where: { $0.url == url })?.isDirectory == true { browser.navigate(url) }
                else { NSWorkspace.shared.open(url) }
            }
            .onChange(of: sortOrder) { _, value in
                guard let first = value.first else { return }
                let key: BrowserSortKey = first.keyPath == \BrowserItem.sortSize ? .size : (first.keyPath == \BrowserItem.sortModified ? .modified : (first.keyPath == \BrowserItem.sortAdded ? .added : (first.keyPath == \BrowserItem.kind ? .kind : .name)))
                if browser.sortKey != key { browser.sortKey = key }
                if browser.ascending != (first.order == .forward) { browser.ascending = first.order == .forward }
            }
            .onChange(of: browser.sortKey) { _, _ in syncSort() }
            .onChange(of: browser.ascending) { _, _ in syncSort() }
            .onChange(of: browser.revealedURL) { _, url in if let url { proxy.scrollTo(url, anchor: .center) } }
            .onAppear { syncSort(); if let url = browser.revealedURL { proxy.scrollTo(url, anchor: .center) } }
        }
    }
    private func syncSort() {
        let order: SortOrder = browser.ascending ? .forward : .reverse
        switch browser.sortKey {
        case .name: sortOrder = [KeyPathComparator(\BrowserItem.name, order: order)]
        case .size: sortOrder = [KeyPathComparator(\BrowserItem.sortSize, order: order)]
        case .kind: sortOrder = [KeyPathComparator(\BrowserItem.kind, order: order)]
        case .added: sortOrder = [KeyPathComparator(\BrowserItem.sortAdded, order: order)]
        case .modified: sortOrder = [KeyPathComparator(\BrowserItem.sortModified, order: order)]
        }
    }
}

/// Very light row tints so files from different shooting days are distinguishable in the list view.
/// Only active when the folder actually mixes days, so single-day cards look unchanged.
private struct DayTintPalette {
    private var byDay: [Date: Color] = [:]
    private let active: Bool
    init(items: [BrowserItem]) {
        let calendar = Calendar.current
        let days = Set(items.compactMap { $0.modified ?? $0.added }.map { calendar.startOfDay(for: $0) }).sorted()
        let palette: [Color] = [
            Color(red: 0.36, green: 0.62, blue: 0.98),
            Color(red: 0.98, green: 0.68, blue: 0.38),
            Color(red: 0.66, green: 0.54, blue: 0.94),
            Color(red: 0.38, green: 0.80, blue: 0.72),
            Color(red: 0.93, green: 0.55, blue: 0.66)
        ]
        for (index, day) in days.enumerated() { byDay[day] = palette[index % palette.count] }
        active = days.count > 1
    }
    func fill(for item: BrowserItem) -> Color {
        guard active, let date = item.modified ?? item.added else { return .clear }
        return (byDay[Calendar.current.startOfDay(for: date)] ?? .clear).opacity(0.08)
    }
}
