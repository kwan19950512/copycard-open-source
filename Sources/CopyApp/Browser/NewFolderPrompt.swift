import AppKit
import ObjectiveC
/// Sheet based prompts keep the main window responsive and cannot drag its frame or resize state around.
@MainActor enum NewFolderPrompt {
    /// The text field consumes Return before the alert's default button sees it, so wire the
    /// field action to click "创建" and give Esc an explicit cancel key equivalent.
    private static var controllerKey: UInt8 = 0
    private final class Controller: NSObject {
        weak var alert: NSAlert?
        weak var field: NSTextField?
        @objc func submit(_ sender: Any?) {
            guard let alert, let field else { return }
            alert.window.makeFirstResponder(field)
            alert.buttons.first?.performClick(nil)
        }
    }
    static func present(defaultName: String = "新建文件夹", completion: @escaping @MainActor (String?) -> Void) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { completion(nil); return }
        let alert = NSAlert()
        alert.messageText = "新建文件夹"
        alert.informativeText = "输入名称后按回车创建；默认名称已选中，可直接输入替换。"
        let field = SelectingTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultName
        field.placeholderString = "文件夹名称"
        alert.accessoryView = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        alert.buttons[1].keyEquivalent = "\u{1b}"
        let controller = Controller(); controller.alert = alert; controller.field = field
        field.target = controller
        field.action = #selector(Controller.submit(_:))
        objc_setAssociatedObject(alert, &controllerKey, controller, .OBJC_ASSOCIATION_RETAIN)
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            let value = response == .alertFirstButtonReturn ? field.stringValue : nil
            objc_setAssociatedObject(alert, &controllerKey, nil, .OBJC_ASSOCIATION_RETAIN)
            Task { @MainActor in completion(value) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            alert.window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
    }
}

final class SelectingTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { currentEditor()?.selectAll(nil) }
        return focused
    }
    override func selectText(_ sender: Any?) {
        super.selectText(sender)
        currentEditor()?.selectAll(nil)
    }
}
