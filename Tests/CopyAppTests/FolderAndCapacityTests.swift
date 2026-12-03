import XCTest
import AppKit
import CopyCore
@testable import CopyApp

final class FolderAndCapacityTests: XCTestCase {
    @MainActor func testNewFolderFieldSelectsDefaultNameOnFocus() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let field = SelectingTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = "新建文件夹"
        window.contentView = field
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = field.currentEditor() as? NSTextView
        XCTAssertEqual(editor?.selectedRange, NSRange(location: 0, length: ("新建文件夹" as NSString).length))
        window.orderOut(nil)
    }
    func testReadErrorsAreExplainedInChinese() throws {
        XCTAssertTrue(BrowserModel.readable(POSIXError(.EACCES)).contains("没有访问这个位置的权限"))
        XCTAssertTrue(BrowserModel.readable(POSIXError(.ENOENT)).contains("不存在"))
        XCTAssertEqual(BrowserModel.readable(CopyProblem.invalid("自定义错误")), "自定义错误")
        // Real FileManager errors arrive as NSCocoaErrorDomain, not POSIXError.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-unreadable-" + UUID().uuidString)
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        XCTAssertThrowsError(try BrowserModel.readDirectory(locked)) { error in
            let message = BrowserModel.readable(error)
            XCTAssertTrue(message.contains("权限"), message)
            XCTAssertFalse(message.contains("couldn"), message)
        }
    }
    @MainActor func testErrorNoticeDoesNotResizeOrLockWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-window-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let application = NSApplication.shared
        let existing = Set(application.windows.map(ObjectIdentifier.init))
        let app = AppModel(storage: root.appendingPathComponent("state"))
        app.openWindow(location: root)
        var window: NSWindow?
        for _ in 0..<200 {
            window = application.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.isVisible }
            if window != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let opened = try XCTUnwrap(window)
        defer { opened.close() }
        let before = opened.frame
        app.error = "测试错误：这条提示不应改变窗口尺寸或缩放能力"
        for _ in 0..<60 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(opened.frame.size, before.size)
        XCTAssertTrue(opened.styleMask.contains(.resizable))
        let clamped = opened.delegate?.windowWillResize?(opened, to: NSSize(width: 300, height: 300))
        XCTAssertNotNil(clamped)
        XCTAssertGreaterThanOrEqual(clamped?.width ?? 0, 680)
        XCTAssertGreaterThanOrEqual(clamped?.height ?? 0, 450)
        app.error = nil
    }
    @MainActor private func preparedApp() async throws -> (AppModel, URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-action-" + UUID().uuidString)
        let source = root.appendingPathComponent("card/clip.mp4")
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: source)
        let app = AppModel(storage: root.appendingPathComponent("state"))
        app.prepare(sources: [source], destination: target)
        for _ in 0..<500 {
            if app.draft != nil, app.draftPreflight != nil, !app.preparing { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(app.draft)
        XCTAssertNotNil(app.draftPreflight)
        return (app, root, source, target)
    }
    @MainActor func testRetargetFailureShowsRetryableStateInsteadOfSpinner() async throws {
        let (app, root, _, _) = try await preparedApp()
        defer { app.cancelDraft(); try? FileManager.default.removeItem(at: root) }
        app.retargetDraft(to: URL(fileURLWithPath: "/dev/null/not-a-dir/sub"))
        for _ in 0..<500 {
            if !app.preparing, app.draftPreflight != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let check = try XCTUnwrap(app.draftPreflight)
        XCTAssertFalse(check.canStart)
        XCTAssertTrue(check.blockers.contains { $0.hasPrefix("目标未更新") })
    }
    @MainActor func testSpaceBlockerTriggersAutomaticRecheckWhenAppReactivates() async throws {
        let (app, root, _, _) = try await preparedApp()
        defer { app.cancelDraft(); try? FileManager.default.removeItem(at: root) }
        app.draftPreflight = PreflightResult(blockers: ["即时可用空间不足：还差 1 字节"], conflicts: [], requiredBytes: 1,
                                             projectedFree: nil, immediateFree: 0, importantCapacity: nil)
        app.recheckDraftSpaceIfNeeded()
        XCTAssertTrue(app.preparing)
        await app.preparationTask?.value
        let check = try XCTUnwrap(app.draftPreflight)
        XCTAssertFalse(check.blockers.contains { $0.contains("即时可用空间不足") })
    }
    func testLightweightCapacityMatchesInspection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-capacity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let direct = try XCTUnwrap(VolumeInspector.immediateCapacity(root))
        let inspected = try XCTUnwrap(VolumeInspector().inspect(root).immediateFree)
        XCTAssertGreaterThan(direct, 0)
        XCTAssertEqual(Double(direct), Double(inspected), accuracy: Double(inspected) * 0.1 + 100_000_000)
        let effective = try XCTUnwrap(VolumeInspector.effectiveCapacity(root))
        XCTAssertGreaterThanOrEqual(effective, direct)
    }
    @MainActor func testFreeSpaceRefreshKeepsListing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-freespace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("abc".utf8).write(to: root.appendingPathComponent("A.txt"))
        let model = BrowserModel(location: root)
        model.refresh()
        for _ in 0..<200 {
            if !model.items.isEmpty { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let listing = model.items.map(\.url)
        XCTAssertEqual(listing.count, 1)
        model.refreshFreeSpace()
        for _ in 0..<200 {
            if model.freeBytes != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(model.freeBytes)
        XCTAssertEqual(model.items.map(\.url), listing, "capacity refresh must not rebuild or clear the listing")
        XCTAssertEqual(model.location, root)
    }
}
