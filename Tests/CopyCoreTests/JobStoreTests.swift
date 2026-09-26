import XCTest
@testable import CopyCore

final class JobStoreTests: XCTestCase {
    func testRestoredRunningBecomesPaused() throws {
        let fs = try TestFiles(); let store = JobStore(directory: fs.root.appendingPathComponent("state"))
        var job = try testJob(fs); job.state = .running
        try store.save([job]); let loaded = try store.load()
        XCTAssertEqual(loaded.first?.id, job.id); XCTAssertEqual(loaded.first?.state, .paused)
    }
    func testCorruptSnapshotIsNotSilentlyEmpty() throws {
        let fs = try TestFiles(); try fs.file("state/jobs.json", Data("broken".utf8))
        XCTAssertThrowsError(try JobStore(directory: fs.root.appendingPathComponent("state")).load())
        XCTAssertEqual(try String(contentsOf: fs.root.appendingPathComponent("state/jobs.json")), "broken")
    }
    func testCompletedHistoryPersistsOffline() throws {
        let fs = try TestFiles(); let store = JobStore(directory: fs.root.appendingPathComponent("state"))
        var job = try testJob(fs); job.state = .completed
        try store.save([job]); XCTAssertEqual(try store.load().first?.state, .completed)
    }
}
