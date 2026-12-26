import SwiftUI
import AppKit
import CopyCore

struct NavyActionStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        NavyActionBody(configuration: configuration, primary: primary)
    }
}

private struct NavyActionBody: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTheme) private var theme
    @State private var hovering = false
    var body: some View {
        let foreground: Color = {
            if !enabled { return theme.secondaryActionText.opacity(0.4) }
            return primary ? theme.primaryActionText : theme.secondaryActionText
        }()
        let fill: Color = {
            guard enabled else { return theme.secondaryAction.opacity(0.55) }
            if primary { return theme.primaryAction.opacity(hovering ? 1 : 0.94) }
            return hovering ? theme.secondaryActionHover : theme.secondaryAction
        }()
        configuration.label.font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(foreground)
            .background(fill, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius)
                .stroke(primary
                        ? (theme.skin == .navy ? Color.white.opacity(0.08) : Color.white.opacity(0.35))
                        : theme.secondaryActionBorder.opacity(hovering ? 1 : 0.85)))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(Motion.resolve(Motion.micro, reduceMotion: reduceMotion), value: hovering)
            .animation(Motion.resolve(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

struct WorkspaceView: View {
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var app: AppModel
    @ObservedObject private var registry: WindowRegistry
    @AppStorage("appSkin") private var skinRaw = AppSkin.navy.rawValue
    @AppStorage("queuePinned") private var queuePinned = false
    @State private var queueWasExpanded = false
    init(workspace: WorkspaceModel, app: AppModel) { self.workspace = workspace; self.app = app; registry = app.registry }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let theme = AppTheme.named(skinRaw)
        GeometryReader { geometry in
        let panelWidth = min(760, max(320, geometry.size.width - 32))
        let panelListHeight = min(260, max(120, geometry.size.height * 0.30))
        ZStack(alignment: .bottom) {
        VStack(spacing: 0) {
            HSplitView {
                BrowserView(browser: workspace.left, app: app)
            }.frame(maxHeight: .infinity)
            Divider()
            if app.preparing && app.draft == nil {
                HStack {
                    ProgressView(app.preparationLabel).controlSize(.small)
                    Spacer()
                    Button("取消准备") { app.cancelDraft() }.keyboardShortcut(.cancelAction)
                }.padding(12)
            }
            Group {
                if let job = app.draft {
                    TransferPreview(job: job, app: app, compact: geometry.size.height < 760)
                        .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
                } else if !app.copiedBatches.isEmpty {
                    PendingCopyStrip(app: app)
                        .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
                }
            }
            .animation(Motion.resolve(Motion.panel, reduceMotion: reduceMotion), value: app.draft?.id)
            .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: app.copiedBatches.isEmpty)
            .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: app.notice)
            if let notice = app.notice {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(notice).font(.callout)
                    Spacer()
                    if !app.undoCopyBatches.isEmpty {
                        Button("撤销") { app.undoPendingCopy() }.buttonStyle(.link)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(theme.noticeBackground)
                .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
                .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: app.notice)
            }
            if app.queueExpanded && queuePinned {
                TaskQueueView(app: app, maxListHeight: panelListHeight)
                    .frame(maxWidth: panelWidth)
                    .padding(.horizontal, 16).padding(.top, 8)
                    .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
            }
            Color.clear.frame(height: 44)
        }
        if app.queueExpanded && !queuePinned {
            ZStack(alignment: .bottom) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { app.queueExpanded = false }
                TaskQueueView(app: app, maxListHeight: panelListHeight)
                    .frame(maxWidth: panelWidth)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 44)
                    .shadow(color: .black.opacity(theme.skin == .projection ? 0.6 : 0.35), radius: 18, y: 8)
                    .transition(Motion.slideIn(.bottom, reduceMotion: reduceMotion))
            }
            .transition(.opacity)
        }
        TaskDock(app: app).padding(.bottom, 4)
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        .preferredColorScheme(.dark)
        .background(theme.rootGradient)
        .overlay(alignment: .top) {
            if let error = app.error {
                ErrorBanner(message: error) { app.error = nil }
                    .padding(.horizontal, 16).padding(.top, 122)
                    .transition(Motion.slideIn(.top, reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.resolve(Motion.standard, reduceMotion: reduceMotion), value: app.error)
        .animation(Motion.resolve(Motion.panel, reduceMotion: reduceMotion), value: app.queueExpanded)
        .animation(Motion.resolve(Motion.panel, reduceMotion: reduceMotion), value: queuePinned)
        .tint(theme.accent)
        .environment(\.appTheme, theme)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            app.refreshClipboardSelection()
            app.refreshDiskCapacity()
            app.recheckDraftSpaceIfNeeded()
        }
        .onChange(of: app.draft?.id) { _, id in
            if id != nil {
                queueWasExpanded = app.queueExpanded
                if geometry.size.height < 700, !queuePinned { app.queueExpanded = false }
            } else if queueWasExpanded {
                app.queueExpanded = true
                queueWasExpanded = false
            }
        }
        }
    }
}

private struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.appTheme) private var theme
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.danger)
            Text(message).font(.callout).lineLimit(4).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).help(message)
            Button(action: dismiss) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).help("关闭提示").accessibilityLabel("关闭提示")
        }
        .padding(10)
        .background(theme.skin == .navy ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(theme.errorBackground),
                    in: RoundedRectangle(cornerRadius: theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.danger.opacity(0.55)))
        .shadow(color: .black.opacity(theme.skin == .projection ? 0.5 : 0.28), radius: 14, y: 6)
        .frame(maxWidth: 720)
    }
}

struct BrowserView: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var app: AppModel
    @AppStorage("showRecentLocations") private var showRecentLocations = false
    @AppStorage("appSkin") private var skinRaw = AppSkin.navy.rawValue
    @Environment(\.appTheme) private var theme
    @State private var volumes: [URL] = []
    @State private var dropTargeted = false
    @StateObject private var dropRequests = DropRequestCoordinator()
    @State private var aiReview: AIReviewModel?
    @State private var preparingAI = false
    @StateObject private var tree = DirectoryTreeModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HSplitView {
            List {
                Section("设备与储存卡") {
                    ForEach(volumes, id: \.self) { volume in
                        HStack {
                            sidebar(volume.path == "/" ? "系统磁盘" : volume.lastPathComponent, "externaldrive", volume)
                            if (try? volume.resourceValues(forKeys: [.volumeIsEjectableKey]).volumeIsEjectable) == true {
                                let inUse = volumeInUse(volume)
                                Button { app.eject(volume) } label: {
                                    Image(systemName: "eject")
                                        .overlay(alignment: .topTrailing) {
                                            if inUse { Circle().fill(Color.orange).frame(width: 4, height: 4).offset(x: 2, y: -1) }
                                        }
                                }
                                    .buttonStyle(.borderless)
                                    .disabled(inUse)
                                    .help(inUse ? "有任务正在使用这个储存卡，完成或取消后再推出" : "推出")
                            }
                        }
                    }
                }
                Section("常用位置") {
                    sidebar("个人文件夹", "house", FileManager.default.homeDirectoryForCurrentUser)
                    sidebar("桌面", "desktopcomputer", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"))
                    sidebar("文稿", "doc", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents"))
                    sidebar("下载", "arrow.down.circle", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
                }
                if showRecentLocations, !app.recent.isEmpty {
                    Section("最近位置") { ForEach(app.recent, id: \.self) { sidebar($0.lastPathComponent, "clock", $0) } }
                }
                Section {
                    Button { chooseLocation() } label: {
                        Label("选择其他位置…", systemImage: "folder")
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.listStyle(.sidebar).scrollContentBackground(.hidden).frame(minWidth: 175, idealWidth: 205, maxWidth: 235, maxHeight: .infinity)
                .background(theme.sidebar)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { browser.back() } label: { Image(systemName: "chevron.left") }.help("返回")
                    Button { browser.forward() } label: { Image(systemName: "chevron.right") }.help("前进")
                    Button { browser.navigate(browser.location.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }.help("上一级")
                    BrowserPathBar(browser: browser, app: app).frame(minWidth: 100, maxWidth: .infinity)
                    Picker("视图", selection: $browser.mode) {
                        Image(systemName: "square.grid.2x2").tag(BrowserMode.icons)
                        Image(systemName: "list.bullet").tag(BrowserMode.list)
                        Image(systemName: "rectangle.split.3x1").tag(BrowserMode.columns)
                    }.pickerStyle(.segmented).frame(width: 115).labelsHidden()
                    BrowserSortMenu(browser: browser)
                    Button { browser.refresh() } label: { Image(systemName: "arrow.clockwise") }
                }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 7).background(theme.toolbar)
                HStack {
                        Button { app.copySelection(browser) } label: { Label("复制所选", systemImage: "doc.on.doc") }
                            .buttonStyle(NavyActionStyle()).disabled(browser.selected.isEmpty || app.acceptingDraft)
                            .help("追加到多卡待拷贝清单（⌘C），不替换已有来源")
                        Button { app.paste(into: browser.location) } label: { Label("粘贴到这里", systemImage: "doc.on.clipboard") }
                            .buttonStyle(NavyActionStyle(primary: true)).disabled(app.hasDraftActivity || app.copiedBatches.isEmpty)
                            .help(app.copiedBatches.isEmpty ? "先在来源选中文件并点「复制所选」" : "检查后加入待开始队列（⌘V）")
                        if app.copiedBatches.count > 1,
                           let batch = app.copiedBatches.first(where: { $0.id == app.selectedCopyBatchID }) {
                            Text("当前批次：\(batch.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Button { createFolder() } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                            .buttonStyle(NavyActionStyle())
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                        Spacer(minLength: 0)
                        Menu {
                            Button("选择目标拷贝…") { chooseDestination() }.disabled(browser.selected.isEmpty || app.hasDraftActivity)
                            Button("拷贝当前文件夹…") { chooseDestination(currentFolder: true) }.disabled(app.hasDraftActivity)
                            Button("全选") { browser.select(Set(browser.items.map(\.url))) }
                            Divider()
                            Section("界面皮肤") {
                                ForEach(AppSkin.allCases) { skin in
                                    Button {
                                        skinRaw = skin.rawValue
                                    } label: {
                                        Label(skin.title, systemImage: skinRaw == skin.rawValue ? "checkmark.circle.fill" : "circle")
                                    }
                                }
                            }
                        } label: { Label("更多", systemImage: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                        if app.aiService.configured {
                            AIEntryButton(browser: browser, app: app, review: $aiReview, preparing: $preparingAI)
                        }
                }.controlSize(.regular).padding(.horizontal, 14).padding(.vertical, 9)
                    .background(theme.actionBar)
                Divider()
                Group {
                    if let error = browser.error {
                        VStack(spacing: 12) {
                            ContentUnavailableView("无法读取这个位置", systemImage: "folder.badge.questionmark", description: Text(error))
                            HStack {
                                Button("重新尝试") { browser.refresh() }
                                Button("选择其他位置…") { chooseLocation() }
                            }
                        }
                    } else if browser.mode == .icons {
                        IconBrowser(browser: browser, app: app, onNewFolder: { createFolder() }).id(browser.location)
                    } else if browser.mode == .list {
                        FileListBrowser(browser: browser, app: app, onNewFolder: { createFolder() })
                    } else { ColumnBrowser(browser: browser, app: app, onNewFolder: { createFolder() }) }
                }
                .id(browser.mode)
                .transition(.opacity)
                .animation(Motion.resolve(Motion.micro, reduceMotion: reduceMotion), value: browser.mode)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                Divider()
                HStack {
                    Text(browser.selected.isEmpty ? "\(browser.items.count) 项" : "已选 \(browser.selectionCount) 项 · \(browser.selectionStatisticsFailed ? "无法统计大小" : bytesLabel(browser.selectionBytes))")
                        .fontWeight(browser.selected.isEmpty ? .regular : .semibold)
                    Spacer()
                    Text("可用 \(bytesLabel(browser.freeBytes))").foregroundStyle(.secondary)
                    if browser.mode == .icons { Slider(value: $browser.iconSize, in: 32...112).frame(width: 75).help("图标大小") }
                }.font(.caption).padding(10)
            }.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(theme.canvas)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { reloadVolumes(); forwardRevealError(browser.revealError) }
        .onChange(of: browser.revealError) { _, error in
            forwardRevealError(error)
        }
        .sheet(item: $aiReview) { AIReviewView(model: $0, app: app) }
        .onReceive(NotificationCenter.default.publisher(for: .copyCardAIConfigurationChanged)) { _ in app.aiService.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in reloadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in reloadVolumes(); browser.refresh() }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.accent, lineWidth: 3).padding(8)
                    .transition(.opacity)
                    .overlay(alignment: .top) {
                        Text("松开后打开文件夹，或定位文件，不会开始拷贝")
                            .font(.callout.weight(.semibold)).padding(10).background(.regularMaterial, in: Capsule()).padding(18)
                    }.allowsHitTesting(false)
            }
        }
        .animation(Motion.resolve(Motion.micro, reduceMotion: reduceMotion), value: dropTargeted)
        .onDrop(of: ["public.file-url"], isTargeted: $dropTargeted) { providers in
            browser.beginNewDrop()
            let revision = browser.interactionRevision
            dropRequests.submit(providers, isValid: { browser.interactionRevision == revision }, apply: { try browser.revealDroppedFolders($0) }, fail: { app.error = FileErrorMessage.describe($0) + "\n之前的文件选择已清除，请重新选择。" })
            return true
        }
    }
    private func sidebar(_ name: String, _ icon: String, _ url: URL) -> some View {
        ForEach(tree.visibleNodes(root: url)) { node in
            DirectoryTreeRow(name: node.depth == 0 ? name : node.url.lastPathComponent,
                             icon: node.depth == 0 ? icon : "folder", url: node.url,
                             depth: node.depth, tree: tree, browser: browser, app: app)
        }
    }
    private func forwardRevealError(_ error: String?) {
        if let error { app.error = error; browser.revealError = nil }
    }
    private func createFolder() {
        app.error = nil
        let base = "新建文件夹"
        var candidate = base
        var index = 2
        while FileManager.default.fileExists(atPath: browser.location.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(index)"; index += 1
        }
        NewFolderPrompt.present(defaultName: candidate) { name in
            guard let name else { return }
            do {
                guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != ".." else {
                    throw CopyProblem.invalid("文件夹名称不能为空，也不能含斜杠或使用 .、..")
                }
                let url = browser.location.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                browser.selectAfterRefresh([url])
            } catch { app.error = FileErrorMessage.describe(error) }
        }
    }
    private func chooseLocation() {
        app.error = nil
        app.chooseFolder(message: "选择一个位置浏览；不会开始拷贝。", createDirectories: false) { url in
            guard let url else { return }
            do { try app.directoryAccess.recordSelection([url], confirmBuild: false) }
            catch { app.error = "位置已选中，但未能保存访问记录：\(FileErrorMessage.describe(error))" }
            browser.navigate(url); app.remember(url)
        }
    }
    private func chooseDestination(currentFolder: Bool = false) {
        app.error = nil
        let sources = currentFolder ? [browser.location] : Array(browser.selected)
        app.chooseFolder(message: "选择目标文件夹。随后会显示路径与容量预览。", createDirectories: true) { destination in
            guard let destination else { return }
            app.prepare(sources: sources, destination: destination)
        }
    }
    private func volumeInUse(_ volume: URL) -> Bool {
        let root = volume.standardizedFileURL.path
        return app.snapshot.jobs.contains { job in
            guard [.running, .queued, .paused, .needsAttention].contains(job.state) else { return false }
            let destination = job.destination.standardizedFileURL.path
            if destination == root || destination.hasPrefix(root.hasSuffix("/") ? root : root + "/") { return true }
            return job.manifest.selections.contains { selection in
                let source = selection.root.standardizedFileURL.path
                return source == root || source.hasPrefix(root.hasSuffix("/") ? root : root + "/")
            }
        }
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
        Menu {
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
                    } catch { app.error = FileErrorMessage.describe(error) }
                }
            } label: {
                Label(preparing ? "准备目录信息…" : "智能整理", systemImage: "sparkles")
            }
                .disabled(service.reason != nil || browser.selected.isEmpty || preparing)
                .help(service.reason ?? "预览目录信息后，由你决定是否发送")
            if service.failed { Button("重新检查") { service.refresh() }.help("重新开放智能入口，实际连接将在确认发送后重试") }
            SettingsLink { Label(service.configured ? "设置" : "配置 AI", systemImage: "gearshape") }.help(service.reason ?? "设置")
        } label: { Image(systemName: "sparkles") }
            .help("智能整理与 AI 设置").accessibilityLabel("智能整理与 AI 设置")
            .onReceive(NotificationCenter.default.publisher(for: .copyCardAIConfigurationChanged)) { _ in service.refresh() }
    }
}
