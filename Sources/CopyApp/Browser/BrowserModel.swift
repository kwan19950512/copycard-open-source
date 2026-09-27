import Foundation
import Combine
import CopyCore

enum BrowserMode: String, CaseIterable { case icons, columns }
struct BrowserItem: Identifiable, Hashable {
    var url: URL
    var isDirectory: Bool
    var size: Int64
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var symbolName: String {
        if isDirectory { return "folder.fill" }
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "mxf", "braw", "r3d", "avi": return "film"
        case "jpg", "jpeg", "png", "heic", "arw", "cr3", "dng": return "photo"
        case "wav", "mp3", "aac": return "waveform"
        default: return "doc"
        }
    }
}
@MainActor final class BrowserModel: ObservableObject {
    @Published var location: URL
    @Published var selected: Set<URL> = []
    @Published var items: [BrowserItem] = []
    @Published var mode: BrowserMode = .icons
    @Published var iconSize: Double = 64
    @Published var selectionBytes: Int64?
    @Published var selectionCount: Int = 0
    @Published var freeBytes: Int64?
    @Published var error: String?
    @Published var columnPaths: [URL]
    private var statisticsToken = UUID()
    private var navigationToken = UUID()
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    init(location: URL) { self.location = location; columnPaths = [location] }
    func navigate(_ url: URL) {
        backStack.append(location); forwardStack.removeAll()
        setLocation(url, resetColumns: true)
    }
    private func setLocation(_ url: URL, resetColumns: Bool) {
        location = url; selected = []; selectionBytes = 0; selectionCount = 0
        statisticsToken = UUID()
        if resetColumns { columnPaths = [url] }
        refresh()
    }
    func back() {
        guard let url = backStack.popLast() else { return }
        forwardStack.append(location); setLocation(url, resetColumns: true)
    }
    func forward() {
        guard let url = forwardStack.popLast() else { return }
        backStack.append(location); setLocation(url, resetColumns: true)
    }
    func openColumnFolder(_ url: URL, index: Int) {
        columnPaths = Array(columnPaths.prefix(index + 1)) + [url]
        setLocation(url, resetColumns: false)
    }
    func refresh() {
        let url = location; let token = UUID(); navigationToken = token; error = nil
        Task {
            do {
                let result = try await Task.detached { try Self.readDirectory(url) }.value
                guard navigationToken == token else { return }
                items = result
                let volume = try await Task.detached { try VolumeInspector().inspect(url) }.value
                guard navigationToken == token else { return }; freeBytes = volume.immediateFree
            } catch {
                guard navigationToken == token else { return }
                self.error = error.localizedDescription; items = []; freeBytes = nil
            }
        }
    }
    nonisolated static func readDirectory(_ url: URL) throws -> [BrowserItem] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: .skipsHiddenFiles).map {
            let value = try $0.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return BrowserItem(url: $0, isDirectory: value.isDirectory ?? false, size: Int64(value.fileSize ?? 0))
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    @discardableResult func select(_ urls: Set<URL>) -> UUID {
        selected = urls; selectionBytes = urls.isEmpty ? 0 : nil; selectionCount = urls.count
        let token = UUID(); statisticsToken = token
        if !urls.isEmpty {
            Task {
                do {
                    let result = try await Task.detached {
                        try ManifestBuilder().build(urls.map { SourceSelection(root: $0) })
                    }.value
                    applyStatistics(token: token, count: urls.count, bytes: result.totalBytes)
                } catch { if statisticsToken == token { self.error = error.localizedDescription } }
            }
        }
        return token
    }
    func previewSelection(_ urls: Set<URL>) {
        guard urls != selected else { return }
        statisticsToken = UUID()
        selected = urls; selectionCount = urls.count; selectionBytes = urls.isEmpty ? 0 : nil
    }
    func applyStatistics(token: UUID, count: Int, bytes: Int64) {
        guard token == statisticsToken else { return }; selectionCount = count; selectionBytes = bytes
    }
}
