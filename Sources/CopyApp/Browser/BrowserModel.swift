import Foundation
import Combine
import CopyCore

enum BrowserMode: String, CaseIterable { case icons, list, columns }
enum BrowserSortKey: String, CaseIterable {
    case name, added, modified, size, kind
    var label: String { switch self { case .name: return "名称"; case .added: return "添加日期"; case .modified: return "修改日期"; case .size: return "大小"; case .kind: return "类型" } }
}
struct BrowserItem: Identifiable, Hashable {
    var url: URL
    var isDirectory: Bool
    var size: Int64
    var modified: Date? = nil
    var added: Date? = nil
    var kind: String = ""
    var folderBytes: Int64? = nil
    var sizeFailed = false
    var measuredBytes: Int64? { isDirectory ? folderBytes : size }
    var sortSize: Int64 { measuredBytes ?? .max }
    var sortModified: Date { modified ?? .distantPast }
    var sortAdded: Date { added ?? .distantPast }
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
    @Published var mode: BrowserMode = .icons { didSet { measureFolderSizesIfNeeded() } }
    @Published var sortKey: BrowserSortKey = .name { didSet { resort(); measureFolderSizesIfNeeded() } }
    @Published var ascending = true { didSet { resort() } }
    @Published var iconSize: Double = 64
    @Published var selectionBytes: Int64?
    @Published var selectionCount: Int = 0
    @Published var freeBytes: Int64?
    @Published var error: String?
    @Published var columnPaths: [URL]
    private var statisticsToken = UUID()
    private var navigationToken = UUID()
    private var folderSizeTask: Task<Void, Never>?
    private var revealAfterRefresh: URL?
    @Published var revealedURL: URL?
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    init(location: URL) { self.location = location; columnPaths = [location] }
    func navigate(_ url: URL) {
        backStack.append(location); forwardStack.removeAll()
        setLocation(url, resetColumns: true)
    }
    private func setLocation(_ url: URL, resetColumns: Bool) {
        folderSizeTask?.cancel(); revealAfterRefresh = nil; revealedURL = nil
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
                resort(); measureFolderSizesIfNeeded()
                if let reveal = revealAfterRefresh {
                    revealAfterRefresh = nil
                    if let item = items.first(where: { $0.url.standardizedFileURL == reveal.standardizedFileURL }) {
                        select([item.url]); revealedURL = item.url
                    }
                }
                let volume = try await Task.detached { try VolumeInspector().inspect(url) }.value
                guard navigationToken == token else { return }; freeBytes = volume.immediateFree
            } catch {
                guard navigationToken == token else { return }
                self.error = error.localizedDescription; items = []; freeBytes = nil
            }
        }
    }
    nonisolated static func readDirectory(_ url: URL) throws -> [BrowserItem] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey, .localizedTypeDescriptionKey], options: .skipsHiddenFiles).map {
            let value = try $0.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey, .localizedTypeDescriptionKey])
            return BrowserItem(url: $0, isDirectory: value.isDirectory ?? false, size: Int64(value.fileSize ?? 0), modified: value.contentModificationDate, added: value.addedToDirectoryDate, kind: value.localizedTypeDescription ?? $0.pathExtension)
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    func revealDroppedFolders(_ urls: [URL]) throws {
        guard urls.count == 1, let folder = urls.first, folder.isFileURL,
              try FileFingerprint.read(folder).0 == .directory, folder.path != "/" else {
            throw CopyProblem.invalid("请一次拖入一个普通文件夹；拖入只定位，不创建拷贝任务。")
        }
        navigate(folder.deletingLastPathComponent())
        revealAfterRefresh = folder
    }
    func resort() { items = Self.sorted(items, by: sortKey, ascending: ascending) }
    nonisolated static func sorted(_ values: [BrowserItem], by key: BrowserSortKey, ascending: Bool) -> [BrowserItem] {
        values.sorted { a, b in
            var order: ComparisonResult
            switch key {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .kind: order = a.kind.localizedStandardCompare(b.kind)
            case .size:
                if (a.measuredBytes == nil) != (b.measuredBytes == nil) { return a.measuredBytes != nil }
                order = compare(a.measuredBytes, b.measuredBytes)
            case .added:
                if (a.added == nil) != (b.added == nil) { return a.added != nil }
                order = compare(a.added, b.added)
            case .modified:
                if (a.modified == nil) != (b.modified == nil) { return a.modified != nil }
                order = compare(a.modified, b.modified)
            }
            if order == .orderedSame { order = a.name.localizedStandardCompare(b.name) }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }
    nonisolated private static func compare<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        guard let a, let b else { return .orderedSame }
        return a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
    private func measureFolderSizesIfNeeded() {
        guard mode == .list || sortKey == .size else { return }
        folderSizeTask?.cancel()
        let token = navigationToken
        let folders = items.filter { $0.isDirectory && $0.folderBytes == nil && !$0.sizeFailed }.map(\.url)
        folderSizeTask = Task {
            for url in folders {
                guard !Task.isCancelled, navigationToken == token else { return }
                let worker = Task.detached { try Self.directoryBytes(url) }
                let bytes = await withTaskCancellationHandler(operation: { try? await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, navigationToken == token else { return }
                if let index = items.firstIndex(where: { $0.url == url }) { items[index].folderBytes = bytes; items[index].sizeFailed = bytes == nil }
                resort()
            }
        }
    }
    nonisolated static func directoryBytes(_ root: URL) throws -> Int64 {
        guard try FileFingerprint.read(root).0 == .directory else { throw CopyProblem.invalid("无法统计链接目录") }
        var failure: Error?
        guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in failure = error; return false }) else { throw CopyProblem.invalid("无法统计目录") }
        var total: Int64 = 0
        for case let url as URL in iterator {
            try Task.checkCancellation()
            let (kind, info) = try FileFingerprint.read(url)
            if kind == .unsupported { iterator.skipDescendants(); continue }
            if kind == .file {
                let (sum, overflow) = total.addingReportingOverflow(info.size)
                guard !overflow else { throw CopyProblem.invalid("目录大小超出可计算范围") }; total = sum
            }
        }
        if let failure { throw failure }; return total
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
