import SwiftUI

@main struct CopyCardApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Settings { Text("设置将在此配置校验与 AI 服务").padding(30) }
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("新建窗口") { AppModel.shared.openWindow() }.keyboardShortcut("n")
                }
            }
    }
}
