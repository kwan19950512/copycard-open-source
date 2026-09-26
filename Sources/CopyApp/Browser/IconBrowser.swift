import SwiftUI
import AppKit

struct IconBrowser: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: browser.iconSize + 48), spacing: 12)], spacing: 18) {
                ForEach(browser.items) { item in
                    VStack(spacing: 6) {
                        Image(systemName: item.symbolName).resizable().scaledToFit()
                            .foregroundStyle(item.isDirectory ? Color.blue : Color.secondary)
                            .frame(width: browser.iconSize, height: browser.iconSize)
                        Text(item.name).font(.callout).lineLimit(2).multilineTextAlignment(.center).frame(height: 34)
                    }.padding(8).frame(maxWidth: .infinity)
                        .background(browser.selected.contains(item.url) ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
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
            }.padding(20)
            if browser.items.isEmpty { Text("此文件夹为空").foregroundStyle(.secondary).padding(40) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }
}
