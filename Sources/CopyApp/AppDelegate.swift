import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppModel.shared.openWindow(); AppModel.shared.installKeyboardCommands(); NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppModel.shared.openWindow() }; return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let app = AppModel.shared
        guard app.snapshot.jobs.contains(where: { $0.state == .running || $0.state == .queued }), let queue = app.queue else { return .terminateNow }
        let alert = NSAlert(); alert.messageText = "还有任务正在执行"
        alert.informativeText = "暂停并保存进度后退出，下次打开可以继续。"
        alert.addButton(withTitle: "暂停任务并退出"); alert.addButton(withTitle: "继续拷贝")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            do { try await queue.pauseAllAndWait(); sender.reply(toApplicationShouldTerminate: true) }
            catch { app.error = error.localizedDescription; sender.reply(toApplicationShouldTerminate: false) }
        }
        return .terminateLater
    }
}
