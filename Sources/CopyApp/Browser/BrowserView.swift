import SwiftUI
import AppKit
import CopyCore

struct WorkspaceView: View {
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var app: AppModel
    @ObservedObject private var registry: WindowRegistry
    @State private var aiReview: AIReviewModel?
    @State private var preparingAI = false
    init(workspace: WorkspaceModel, app: AppModel) { self.workspace = workspace; self.app = app; registry = app.registry }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "externaldrive.badge.checkmark").foregroundStyle(.blue)
                Text("拷卡").font(.headline)
                Spacer()
                Button { app.presentDirectoryAccess(in: workspace.id) } label: { Label("访问权限", systemImage: "folder.badge.person.crop") }
                AIEntryButton(browser: workspace.activeBrowser, app: app, review: $aiReview, preparing: $preparingAI)
                if workspace.right != nil {
                    Button("拆成两个窗口") { app.split(workspace) }
                } else {
                    Menu("并排浏览") {
                        Button("在右侧打开当前目录") { workspace.right = BrowserModel(location: workspace.left.location); workspace.right?.refresh() }
                        ForEach(registry.workspaces.filter { $0.id != workspace.id && $0.right == nil }) { other in
                            Button("合并：\(other.left.location.lastPathComponent)") { app.merge(workspace, other: other) }
                        }
                    }.fixedSize()
                }
            }.padding(12).background(.bar)
            if !app.copiedSources.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已复制待粘贴：" + app.copiedSources.map(\.lastPathComponent).joined(separator: "、"))
                            .fontWeight(.medium).lineLimit(1)
                        Text("现在打开目标文件夹，点击“粘贴到这里”。尚未写入文件。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清除待粘贴") { app.clearCopiedSelection() }
                }.padding(12).background(Color.accentColor.opacity(0.07))
            }
            Divider()
            HSplitView {
                BrowserView(browser: workspace.left, app: app)
                    .onChange(of: workspace.left.selected) { _, _ in workspace.activeRight = false }
                    .onChange(of: workspace.left.location) { _, _ in workspace.activeRight = false }
                if let right = workspace.right {
                    BrowserView(browser: right, app: app)
                        .onChange(of: right.selected) { _, _ in workspace.activeRight = true }
                        .onChange(of: right.location) { _, _ in workspace.activeRight = true }
                }
            }
            Divider()
            if app.preparing && app.draft == nil {
                HStack {
                    ProgressView("正在准备拷贝预览，尚未写入文件…").controlSize(.small)
                    Spacer()
                    Button("取消准备") { app.cancelDraft() }.keyboardShortcut(.cancelAction)
                }.padding(12)
            }
            if let job = app.draft { TransferPreview(job: job, app: app) }
            TaskQueueView(app: app)
        }
        .alert("操作未完成", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
            Button("知道了") { app.error = nil }
        } message: { Text(app.error ?? "") }
        .sheet(item: $aiReview) { AIReviewView(model: $0, app: app) }
        .sheet(isPresented: Binding(get: { app.showDirectoryAccess && app.directoryAccessWorkspaceID == workspace.id }, set: { if !$0 && app.directoryAccessWorkspaceID == workspace.id { app.showDirectoryAccess = false } })) { DirectoryAccessView(access: app.directoryAccess) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.refreshClipboardSelection() }
    }
}

struct BrowserView: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    @State private var volumes: [URL] = []
    @State private var newFolder = false
    @State private var folderName = "新建文件夹"
    var body: some View {
        HSplitView {
            List {
                Section("常用位置") {
                    sidebar("个人文件夹", "house", FileManager.default.homeDirectoryForCurrentUser)
                    sidebar("桌面", "desktopcomputer", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"))
                    sidebar("文稿", "doc", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents"))
                    sidebar("下载", "arrow.down.circle", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
                    Button { chooseLocation() } label: {
                        Label("选择其他位置…", systemImage: "folder")
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Section("设备") {
                    ForEach(volumes, id: \.self) { volume in
                        HStack {
                            sidebar(volume.path == "/" ? "系统磁盘" : volume.lastPathComponent, "externaldrive", volume)
                            if (try? volume.resourceValues(forKeys: [.volumeIsEjectableKey]).volumeIsEjectable) == true {
                                Button { app.eject(volume) } label: { Image(systemName: "eject") }.buttonStyle(.borderless).help("手动推出")
                            }
                        }
                    }
                }
                if !app.directoryAccess.locations.isEmpty {
                    Section("已选择的访问位置") {
                        ForEach(app.directoryAccess.locations, id: \.self) { url in sidebar(url.lastPathComponent, "folder.badge.person.crop", url) }
                    }
                }
                if !app.recent.isEmpty {
                    Section("最近位置") { ForEach(app.recent, id: \.self) { sidebar($0.lastPathComponent, "clock", $0) } }
                }
            }.listStyle(.sidebar).frame(minWidth: 145, idealWidth: 165, maxWidth: 220)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { browser.back() } label: { Image(systemName: "chevron.left") }.help("返回")
                    Button { browser.forward() } label: { Image(systemName: "chevron.right") }.help("前进")
                    Button { browser.navigate(browser.location.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }.help("上一级")
                    Text(browser.location.lastPathComponent).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    Picker("视图", selection: $browser.mode) {
                        Image(systemName: "square.grid.2x2").tag(BrowserMode.icons)
                        Image(systemName: "rectangle.split.3x1").tag(BrowserMode.columns)
                    }.pickerStyle(.segmented).frame(width: 80).labelsHidden()
                    Button { browser.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    Button { newFolder = true } label: { Image(systemName: "folder.badge.plus") }.help("新建文件夹")
                }.buttonStyle(.borderless).padding(12)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button { app.copySelection(browser) } label: { Label("复制所选", systemImage: "doc.on.doc") }
                            .buttonStyle(.borderedProminent).disabled(browser.selected.isEmpty)
                            .help("记住所选内容，然后前往目标文件夹（⌘C）")
                        Button { app.paste(into: browser.location) } label: { Label("粘贴到这里", systemImage: "doc.on.clipboard") }
                            .buttonStyle(.borderedProminent).disabled(app.hasDraftActivity)
                            .help("为当前文件夹生成拷贝预览，不立即写入（⌘V）")
                        Spacer(minLength: 0)
                    }.controlSize(.regular)
                    HStack {
                        Button("选择目标拷贝…") { chooseDestination() }.disabled(browser.selected.isEmpty || app.hasDraftActivity)
                        Menu("更多") {
                            Button("拷贝当前文件夹…") { chooseDestination(currentFolder: true) }.disabled(app.hasDraftActivity)
                            Button("全选") { browser.select(Set(browser.items.map(\.url))) }
                        }.fixedSize()
                        Spacer(minLength: 0)
                    }
                }.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
                if let error = browser.error {
                    ContentUnavailableView("无法读取这个位置", systemImage: "folder.badge.questionmark", description: Text(error))
                } else if browser.mode == .icons {
                    IconBrowser(browser: browser, app: app).id(browser.location)
                } else { ColumnBrowser(browser: browser, app: app) }
                Divider()
                BrowserPathBar(browser: browser, app: app)
                HStack {
                    Text(browser.selected.isEmpty ? "\(browser.items.count) 项" : "已选 \(browser.selectionCount) 项 · \(bytesLabel(browser.selectionBytes))")
                        .fontWeight(browser.selected.isEmpty ? .regular : .semibold)
                    Spacer()
                    Text("可用 \(bytesLabel(browser.freeBytes))").foregroundStyle(.secondary)
                    if browser.mode == .icons { Slider(value: $browser.iconSize, in: 32...112).frame(width: 75).help("图标大小") }
                }.font(.caption).padding(10)
            }.frame(minWidth: 300)
        }
        .onAppear { reloadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in reloadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in reloadVolumes(); browser.refresh() }
        .alert("新建文件夹", isPresented: $newFolder) {
            TextField("文件夹名称", text: $folderName)
            Button("创建") {
                do {
                    guard !folderName.isEmpty, !folderName.contains("/"), folderName != ".", folderName != ".." else { return }
                    try FileManager.default.createDirectory(at: browser.location.appendingPathComponent(folderName), withIntermediateDirectories: false)
                    browser.refresh()
                } catch { app.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
    }
    private func sidebar(_ name: String, _ icon: String, _ url: URL) -> some View {
        Button { browser.navigate(url); app.remember(url) } label: {
            Label(name, systemImage: icon).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .listRowBackground(browser.location.standardizedFileURL == url.standardizedFileURL ? Color.accentColor.opacity(0.16) : Color.clear)
            .contextMenu { Button("在新窗口打开") { app.openWindow(location: url) } }
    }
    private func chooseLocation() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            do { try app.directoryAccess.recordSelection([url], confirmBuild: false) }
            catch { app.error = "位置已选中，但未能保存访问记录：\(error.localizedDescription)" }
            browser.navigate(url); app.remember(url)
        }
    }
    private func chooseDestination(currentFolder: Bool = false) {
        let sources = currentFolder ? [browser.location] : Array(browser.selected)
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "选择目标文件夹。随后会显示路径与容量预览。"
        if panel.runModal() == .OK, let destination = panel.url { app.prepare(sources: sources, destination: destination) }
    }
    private func reloadVolumes() { volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [] }
}

private struct AIEntryButton: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    @ObservedObject private var service: AIServiceState
    @Binding var review: AIReviewModel?
    @Binding var preparing: Bool
    init(browser: BrowserModel, app: AppModel, review: Binding<AIReviewModel?>, preparing: Binding<Bool>) {
        self.browser = browser; self.app = app; service = app.aiService; _review = review; _preparing = preparing
    }
    var body: some View {
        HStack {
            Button {
                guard let configuration = service.configuration else { return }
                let urls = Array(browser.selected); preparing = true
                Task {
                    defer { preparing = false }
                    do {
                        let result = try await Task.detached { () -> (CopyManifest, [MetadataBatch]) in
                            let manifest = try ManifestBuilder().build(urls.map { SourceSelection(root: $0) })
                            return (manifest, try MetadataBuilder().build(manifest: manifest))
                        }.value
                        review = AIReviewModel(manifest: result.0, batches: result.1, configuration: configuration)
                    } catch { app.error = error.localizedDescription }
                }
            } label: {
                Label(preparing ? "准备目录信息…" : "智能整理", systemImage: "sparkles")
                    .font(.headline)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(service.reason != nil || browser.selected.isEmpty || preparing)
                .help(service.reason ?? "预览目录信息后，由你决定是否发送")
            if service.failed { Button("重新检查") { service.refresh() }.help("重新开放智能入口，实际连接将在确认发送后重试") }
            SettingsLink { Label(service.configured ? "设置" : "配置 AI", systemImage: "gearshape") }.help(service.reason ?? "设置")
        }.onReceive(NotificationCenter.default.publisher(for: .copyCardAIConfigurationChanged)) { _ in service.refresh() }
    }
}
