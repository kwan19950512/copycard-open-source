import SwiftUI
import AppKit

struct IconBrowser: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    var onNewFolder: () -> Void = {}
    @State private var frames: [URL: CGRect] = [:]
    @State private var marquee: CGRect?
    @State private var initialSelection: Set<URL> = []
    @State private var choosing = false
    @State private var space = UUID()
    private var currentFrames: [URL: CGRect] {
        let urls = Set(browser.items.map(\.url))
        return frames.filter { urls.contains($0.key) }
    }
    var body: some View {
        GeometryReader { viewport in
        ScrollViewReader { proxy in
        ScrollView {
            ZStack(alignment: .topLeading) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: browser.iconSize + 48), spacing: 12)], spacing: 18) {
                ForEach(browser.items) { item in
                    VStack(spacing: 6) {
                        Image(nsImage: SystemFileIcon.image(for: item)).resizable().scaledToFit()
                            .frame(width: browser.iconSize, height: browser.iconSize)
                        Text(item.name).font(.callout).lineLimit(2).multilineTextAlignment(.center).frame(height: 34)
                    }.padding(8).frame(maxWidth: .infinity).id(item.url)
                        .background(browser.selected.contains(item.url) ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: BrowserFrames.self, value: [item.url: geometry.frame(in: .named(space))])
                        })
                        .contextMenu {
                            if item.isDirectory { Button("在新窗口打开") { app.openWindow(location: item.url) } }
                            Button("复制") {
                                if !browser.selected.contains(item.url) { browser.select([item.url]) }
                                app.copySelection(browser)
                            }
                        }
                        .accessibilityElement(children: .combine).accessibilityLabel(item.name)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { browser.select([item.url]) }
                        .onTapGesture(count: 2) { if item.isDirectory { browser.navigate(item.url) } else { NSWorkspace.shared.open(item.url) } }
                        .onTapGesture {
                            var selected = NSEvent.modifierFlags.contains(.command) ? browser.selected : []
                            if selected.contains(item.url) { selected.remove(item.url) } else { selected.insert(item.url) }
                            browser.select(selected)
                        }
                }
            }.padding(20).frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
            if browser.items.isEmpty { Text("此文件夹为空").foregroundStyle(.secondary).padding(40).allowsHitTesting(false) }
            if let rect = marquee {
                Rectangle().fill(Color.accentColor.opacity(0.12))
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1))
                    .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY).allowsHitTesting(false)
            }
            }.coordinateSpace(name: space).contentShape(Rectangle())
                .onPreferenceChange(BrowserFrames.self) { frames = $0 }
                .simultaneousGesture(SpatialTapGesture().onEnded { value in
                    if !currentFrames.values.contains(where: { $0.contains(value.location) }) { browser.select([]) }
                })
                .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                    .onChanged { value in
                        if !choosing {
                            guard !currentFrames.values.contains(where: { $0.contains(value.startLocation) }) else { return }
                            choosing = true
                            initialSelection = NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty ? [] : browser.selected
                        }
                        let rect = BrowserInteraction.rectangle(from: value.startLocation, to: value.location)
                        marquee = rect
                        browser.previewSelection(BrowserInteraction.selection(in: rect, frames: currentFrames, keeping: initialSelection, allowed: Set(browser.items.map(\.url))))
                    }.onEnded { _ in
                        if choosing { browser.select(browser.selected) }
                        choosing = false; marquee = nil
                    })
                .contextMenu {
                    Button("新建文件夹") { onNewFolder() }
                    Button("在新窗口打开当前文件夹") { app.openWindow(location: browser.location) }
                }
                .onChange(of: browser.location) { _, _ in frames = [:]; marquee = nil; choosing = false }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
            .onChange(of: browser.revealedURL) { _, url in if let url { proxy.scrollTo(url, anchor: .center) } }
            .onAppear { if let url = browser.revealedURL { proxy.scrollTo(url, anchor: .center) } }
        }
        }
    }
}
