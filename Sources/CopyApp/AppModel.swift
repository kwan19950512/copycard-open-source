import SwiftUI
import AppKit
import CopyCore

@MainActor final class AppModel: ObservableObject {
    static let shared = AppModel()
    let registry = WindowRegistry()
    let queue: TransferQueue?
    @Published var snapshot = QueueSnapshot(jobs: [], progress: [:], persistenceError: nil)
    @Published var error: String?
    @Published var recent: [URL] = []
    private var controllers: [UUID: BrowserWindowController] = [:]
    init(storage: URL? = nil) {
        let directory = storage ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CopyCard")
        do { queue = try TransferQueue(store: JobStore(directory: directory)) }
        catch { queue = nil; self.error = "无法加载任务记录，原记录已保留：\(error.localizedDescription)" }
        recent = (UserDefaults.standard.stringArray(forKey: "recentLocations") ?? []).map { URL(fileURLWithPath: $0) }
        if let queue {
            Task { for await value in await queue.updates() { snapshot = value } }
        }
    }
    func openWindow(location: URL? = nil) {
        show(registry.create(location: location ?? FileManager.default.homeDirectoryForCurrentUser))
    }
    private func show(_ workspace: WorkspaceModel) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "拷卡"; window.minSize = NSSize(width: 680, height: 450)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkspaceView(workspace: workspace, app: self))
        let controller = BrowserWindowController(window: window)
        controller.onClose = { [weak self] in
            self?.registry.workspaces.removeAll { $0.id == workspace.id }; self?.controllers[workspace.id] = nil
        }
        window.delegate = controller; controllers[workspace.id] = controller
        window.center(); controller.showWindow(nil); window.makeKeyAndOrderFront(nil)
        workspace.left.refresh(); workspace.right?.refresh()
    }
    func merge(_ workspace: WorkspaceModel, other: WorkspaceModel) {
        guard workspace.right == nil, other.right == nil else { return }
        registry.merge(workspace, other); controllers[other.id]?.window?.close()
    }
    func split(_ workspace: WorkspaceModel) {
        if let other = registry.split(workspace) { show(other) }
    }
    func remember(_ url: URL) {
        recent.removeAll { $0 == url }; recent.insert(url, at: 0); recent = Array(recent.prefix(10))
        UserDefaults.standard.set(recent.map(\.path), forKey: "recentLocations")
    }
}

@MainActor private final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    func windowWillClose(_ notification: Notification) { onClose?() }
}

func bytesLabel(_ value: Int64?) -> String {
    guard let value else { return "正在统计…" }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}
