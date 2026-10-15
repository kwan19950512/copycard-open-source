import XCTest
import AppKit
import CopyCore
@testable import CopyApp

final class MulticardTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copycard-next-" + UUID().uuidString)
        for path in ["cardA/DCIM", "cardB/DCIM", "target"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true) }
        try Data("aaa".utf8).write(to: root.appendingPathComponent("cardA/DCIM/a.mp4"))
        try Data("bbbb".utf8).write(to: root.appendingPathComponent("cardB/DCIM/b.mp4"))
        return root
    }
    @MainActor func testShelfAccumulatesDeduplicatesAndSurvivesSystemClipboard() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        let a = root.appendingPathComponent("cardA"), b = root.appendingPathComponent("cardB")
        app.appendCopiedSources([a]); app.appendCopiedSources([b, a]); XCTAssertEqual(Set(app.copiedSources), [a,b])
        app.appendCopiedSources([a.appendingPathComponent("DCIM/a.mp4")]); XCTAssertEqual(app.copiedSources.count, 2)
        app.refreshClipboardSelection(); XCTAssertEqual(app.copiedSources.count, 2)
        app.removeCopiedSource(a); XCTAssertEqual(app.copiedSources, [b])
        let board = NSPasteboard.withUniqueName(); app.clearCopiedSelection(pasteboard: board); XCTAssertTrue(app.copiedSources.isEmpty)
        try await app.queue?.closeSession()
    }
    @MainActor func testNewSourceInvalidatesOnlyUnconfirmedPreview() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state")), a = root.appendingPathComponent("cardA"), b = root.appendingPathComponent("cardB"), target = root.appendingPathComponent("target")
        app.appendCopiedSources([a]); app.paste(into: target); await app.preparationTask?.value
        let job = try XCTUnwrap(app.draft)
        try await app.queue!.enqueue(job)
        app.appendCopiedSources([b]); XCTAssertNil(app.draft); XCTAssertEqual(app.copiedSources.count, 2)
        let saved = await app.queue!.snapshot(); XCTAssertEqual(saved.jobs.count, 1)
        XCTAssertEqual(saved.jobs.first?.manifest.selections.first?.root, a)
        try await app.queue?.closeSession()
    }
    func testSeparateCardsBecomeIndependentJobsWithoutDroppingLinks() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("cardA"), b = root.appendingPathComponent("cardB")
        try FileManager.default.createSymbolicLink(at: a.appendingPathComponent("outside-link"), withDestinationURL: b)
        let combined = try await TransferActions().prepare(sources: [a,b], destination: root.appendingPathComponent("target"))
        let ids = ["cardA": "A", "cardB": "B"]
        let jobs = try TransferActions.partition(combined) { url in
            VolumeInfo(id: ids[url.lastPathComponent]!, root: url, immediateFree: 1_000_000_000)
        }
        XCTAssertEqual(jobs.count, 2)
        XCTAssertEqual(jobs.flatMap { $0.manifest.entries }.count, combined.manifest.entries.count)
        XCTAssertEqual(jobs.flatMap { $0.manifest.entries }.filter { $0.kind == .unsupported }.count, 1)
        XCTAssertEqual(Set(jobs.map(\.id)).count, 2)
    }
    @MainActor func testBatchPreviewDetectsCrossCardNameCollisionsAndRetargetsIndividually() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state")), target = root.appendingPathComponent("target")
        let a = try await TransferActions().prepare(sources: [root.appendingPathComponent("cardA/DCIM")], destination: target)
        let b = try await TransferActions().prepare(sources: [root.appendingPathComponent("cardB/DCIM")], destination: target)
        app.draft = a; app.additionalDrafts = [b]; await app.refreshDraftPreflight()
        XCTAssertEqual(app.draftPreflight?.canStart, false)
        let other = root.appendingPathComponent("other"); try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        app.retargetDraft(to: other, jobID: b.id); await app.preparationTask?.value
        XCTAssertEqual(app.draft?.destination, target); XCTAssertEqual(app.additionalDrafts.first?.destination, other)
        XCTAssertEqual(app.draftPreflight?.canStart, true)
        app.cancelDraft(); try await app.queue?.closeSession()
    }
    @MainActor func testDropNavigatesParentAndSelectsWithoutCopying() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("cardA")
        let browser = BrowserModel(location: root.appendingPathComponent("target"))
        try browser.revealDroppedFolders([folder])
        for _ in 0..<150 where browser.revealedURL == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(browser.location.resolvingSymlinksInPath().path, root.resolvingSymlinksInPath().path)
        XCTAssertEqual(browser.selected.map { $0.resolvingSymlinksInPath().path }, [folder.resolvingSymlinksInPath().path])
        XCTAssertEqual(browser.revealedURL?.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)
        XCTAssertThrowsError(try browser.revealDroppedFolders([folder, root.appendingPathComponent("cardB")]))
    }
    func testSortUnknownValuesLastInBothDirections() {
        let a = BrowserItem(url: URL(fileURLWithPath: "/a"), isDirectory: false, size: 3, modified: Date(timeIntervalSince1970: 10), kind: "视频")
        let b = BrowserItem(url: URL(fileURLWithPath: "/b"), isDirectory: false, size: 8, modified: Date(timeIntervalSince1970: 20), kind: "音频")
        let unknown = BrowserItem(url: URL(fileURLWithPath: "/folder"), isDirectory: true, size: 0)
        XCTAssertEqual(BrowserModel.sorted([unknown,b,a], by: .size, ascending: true).map(\.name), ["a","b","folder"])
        XCTAssertEqual(BrowserModel.sorted([a,unknown,b], by: .size, ascending: false).map(\.name), ["b","a","folder"])
        XCTAssertEqual(BrowserModel.sorted([unknown,b,a], by: .modified, ascending: false).map(\.name), ["b","a","folder"])
        XCTAssertEqual(BrowserModel.sorted([b,a], by: .name, ascending: true).map(\.name), ["a","b"])
    }
    func testDirectorySizeCountsContentsNotDirectoryEntryAndSkipsLinks() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("cardA/link"), withDestinationURL: root.appendingPathComponent("cardB"))
        XCTAssertEqual(try BrowserModel.directoryBytes(root.appendingPathComponent("cardA")), 3)
    }
    @MainActor func testNotificationContainsTaskTargetTimeAndExclusion() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var job = try await TransferActions().prepare(sources: [root.appendingPathComponent("cardA")], destination: root.appendingPathComponent("target"))
        job.state = .completed; job.endedAt = Date(timeIntervalSince1970: 1_800_000_000)
        var message = NotificationService.message(for: job)
        XCTAssertTrue(message.title.contains("完成")); XCTAssertTrue(message.body.contains("cardA")); XCTAssertTrue(message.body.contains(job.destination.path))
        XCTAssertTrue(message.body.contains(AppTime.minute(job.endedAt!)))
        job.excludedEntries = [job.manifest.entries[0]]
        message = NotificationService.message(for: job)
        XCTAssertTrue(message.title.contains("排除")); XCTAssertTrue(message.body.contains("未复制、未校验"))
    }
}
