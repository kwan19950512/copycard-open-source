import SwiftUI
import UniformTypeIdentifiers

struct ColumnBrowser: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(browser.columnPaths.enumerated()), id: \.element) { index, url in
                    DirectoryColumn(url: url, index: index, browser: browser, app: app).frame(width: 230)
                    Divider()
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
private struct DirectoryColumn: View {
    let url: URL
    let index: Int
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    @State private var items: [BrowserItem] = []
    @State private var selection: Set<URL> = []
    var body: some View {
        List(items, selection: $selection) { item in
            HStack {
                Image(systemName: item.isDirectory ? "folder.fill" : "doc").foregroundStyle(item.isDirectory ? .blue : .secondary)
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
                if item.isDirectory { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }.tag(item.url)
            .onDrag { FileTransferPayload.provider(urls: browser.selected.contains(item.url) ? Array(browser.selected) : [item.url]) }
            .onDrop(of: [FileTransferPayload.identifier, UTType.fileURL.identifier], isTargeted: nil) { providers in
                guard item.isDirectory else { return false }
                Task { let urls = await FileTransferPayload.read(providers); if !urls.isEmpty { app.prepare(sources: urls, destination: item.url) } }
                return true
            }
        }.listStyle(.plain)
        .task(id: url) { items = (try? await Task.detached { try BrowserModel.readDirectory(url) }.value) ?? [] }
        .onChange(of: selection) { _, urls in
            browser.select(urls)
            if urls.count == 1, let selected = urls.first, items.first(where: { $0.url == selected })?.isDirectory == true {
                browser.openColumnFolder(selected, index: index)
                browser.select(urls)
            }
        }
    }
}
