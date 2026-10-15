import SwiftUI

struct ColumnBrowser: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    var onNewFolder: () -> Void = {}
    var body: some View {
        GeometryReader { viewport in
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(browser.columnPaths.enumerated()), id: \.element) { index, url in
                    DirectoryColumn(url: url, index: index, browser: browser, app: app).frame(width: 230)
                    Divider()
                }
            }.frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor).contentShape(Rectangle())
                    .onTapGesture { browser.select([]) }
                    .contextMenu {
                        Button("新建文件夹") { onNewFolder() }
                        Button("在新窗口打开当前文件夹") { app.openWindow(location: browser.location) }
                    })
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
private struct DirectoryColumn: View {
    let url: URL
    let index: Int
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    @State private var items: [BrowserItem] = []
    @State private var selection: Set<URL> = []
    @State private var frames: [URL: CGRect] = [:]
    @State private var space = UUID()
    private var sortedItems: [BrowserItem] {
        BrowserModel.sorted(url == browser.location ? browser.items : items, by: browser.sortKey, ascending: browser.ascending)
    }
    var body: some View {
        ScrollViewReader { proxy in
        List(sortedItems, selection: $selection) { item in
            HStack {
                Image(nsImage: SystemFileIcon.image(for: item)).resizable().scaledToFit().frame(width: 20, height: 20)
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
                if item.isDirectory { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }.tag(item.url)
                .onTapGesture(count: 2) { if item.isDirectory { browser.openColumnFolder(item.url, index: index) } }
                .background(GeometryReader { geometry in Color.clear.preference(key: BrowserFrames.self, value: [item.url: geometry.frame(in: .named(space))]) })
                .contextMenu {
                    if item.isDirectory { Button("在新窗口打开") { app.openWindow(location: item.url) } }
                    Button("复制") {
                        if !browser.selected.contains(item.url) { browser.select([item.url]) }
                        app.copySelection(browser)
                    }
                }
        }.listStyle(.plain)
        .coordinateSpace(name: space)
        .onPreferenceChange(BrowserFrames.self) { frames = $0 }
        .simultaneousGesture(SpatialTapGesture().onEnded { value in
            if !frames.values.contains(where: { $0.contains(value.location) }) { selection = []; browser.select([]) }
        })
        .contextMenu { Button("在新窗口打开当前文件夹") { app.openWindow(location: url) } }
        .onChange(of: browser.selected) { _, selected in if selected.isEmpty { selection = [] } }
        .onChange(of: browser.revealedURL) { _, revealed in
            if let revealed, url == browser.location { selection = [revealed]; proxy.scrollTo(revealed, anchor: .center) }
        }
        .task(id: url) { items = (try? await Task.detached { try BrowserModel.readDirectory(url) }.value) ?? [] }
        .onChange(of: selection) { _, urls in
            browser.select(urls)
            if urls.count == 1, let selected = urls.first, browser.revealedURL != selected, sortedItems.first(where: { $0.url == selected })?.isDirectory == true {
                browser.openColumnFolder(selected, index: index)
                browser.select(urls)
            }
        }
        }
    }
}
