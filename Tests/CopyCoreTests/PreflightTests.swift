import XCTest
@testable import CopyCore

final class PreflightTests: XCTestCase {
    private func checker(_ root: URL, free: Int64? = 1_000_000_000, readOnly: Bool = false,
                         caseSensitive: Bool = false, maxSize: Int64? = nil,
                         importantCapacity: Int64? = nil) -> Preflight {
        Preflight { _ in VolumeInfo(id: "test", root: root, immediateFree: free, importantCapacity: importantCapacity,
                                   readOnly: readOnly, caseSensitive: caseSensitive, maximumFileSize: maxSize) }
    }
    func testDestinationInsideSourceRejected() throws {
        let fs = try TestFiles(); let f = try fs.file("card/a")
        let m = try ManifestBuilder().build([SourceSelection(root: f.deletingLastPathComponent())])
        XCTAssertFalse(try checker(fs.root).check(manifest: m, destination: f.deletingLastPathComponent().appendingPathComponent("backup")).canStart)
    }
    func testSymlinkEscapeRejected() throws {
        let fs = try TestFiles(); let f = try fs.file("card/a")
        let dest = try fs.directory("dest")
        try FileManager.default.createSymbolicLink(at: dest.appendingPathComponent("a"), withDestinationURL: f)
        let m = try ManifestBuilder().build([SourceSelection(root: f)])
        XCTAssertFalse(try checker(fs.root).check(manifest: m, destination: dest).canStart)
    }
    func testRootAndAncestorSymlinkRejected() throws {
        let fs = try TestFiles(); let file = try fs.file("source/a")
        let outside = try fs.directory("outside")
        let target = fs.root.appendingPathComponent("target")
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: outside)
        let manifest = try ManifestBuilder().build([SourceSelection(root: file)])
        XCTAssertFalse(try checker(fs.root).check(manifest: manifest, destination: target).canStart)
        XCTAssertFalse(try checker(fs.root).check(manifest: manifest, destination: target.appendingPathComponent("nested")).canStart)
    }
    func testExistingTargetsDoNotReserveRecopySpace() throws {
        let fs = try TestFiles(); let file = try fs.file("source/a")
        var manifest = try ManifestBuilder().build([SourceSelection(root: file)])
        manifest.entries[0].fingerprint.size = 1_000_000_000
        let target = try fs.directory("target"); try fs.file("target/a")
        let result = try checker(fs.root, free: 100_000_000).check(manifest: manifest, destination: target)
        XCTAssertTrue(result.canStart, result.blockers.joined())
        XCTAssertEqual(result.requiredBytes, 67_108_864)
    }
    func testCaseAndUnicodeCollision() throws {
        let fs = try TestFiles(); let a = try fs.file("first/Clip.MP4"); let b = try fs.file("second/clip.mp4")
        var m = try ManifestBuilder().build([SourceSelection(root: a), SourceSelection(root: b)])
        XCTAssertFalse(try checker(fs.root).check(manifest: m, destination: fs.root.appendingPathComponent("dest")).canStart)
        if m.entries.count == 2 {
            m.entries[0].relativePath = "é.mp4"; m.entries[1].relativePath = "e\u{301}.mp4"
            XCTAssertFalse(try checker(fs.root).check(manifest: m, destination: fs.root.appendingPathComponent("dest")).canStart)
        }
    }
    func testReservationsUseImmediateFreeSpace() throws {
        let fs = try TestFiles(); let f = try fs.file("card/a")
        let m = try ManifestBuilder().build([SourceSelection(root: f)])
        let dest = fs.root.appendingPathComponent("dest")
        XCTAssertFalse(try checker(fs.root, free: 100_000_000).check(manifest: m, destination: dest, reservedBytes: 50_000_000).canStart)
        XCTAssertFalse(try checker(fs.root, free: nil).check(manifest: m, destination: dest).canStart)
        XCTAssertTrue(try checker(fs.root).check(manifest: m, destination: dest).canStart)
    }
    func testSpaceShortfallAndFreshCapacityAfterCleanup() throws {
        let fs = try TestFiles(); let file = try fs.file("source/a", Data(repeating: 0x61, count: 1_000_000))
        let manifest = try ManifestBuilder().build([SourceSelection(root: file)])
        let dest = fs.root.appendingPathComponent("dest")
        var free: Int64 = 10_000_000
        let preflight = Preflight { _ in VolumeInfo(id: "test", root: fs.root, immediateFree: free, importantCapacity: 20_000_000) }
        let blocked = try preflight.check(manifest: manifest, destination: dest)
        XCTAssertFalse(blocked.canStart)
        XCTAssertGreaterThan(blocked.spaceShortfall, 0)
        XCTAssertTrue(blocked.blockers.contains { $0.contains("可用空间不足") && $0.contains("系统可回收后约") })
        // A fresh check must read the new capacity after the user frees space.
        free = 10_000_000_000
        let relaxed = try preflight.check(manifest: manifest, destination: dest)
        XCTAssertTrue(relaxed.canStart, relaxed.blockers.joined())
        XCTAssertEqual(relaxed.spaceShortfall, 0)
        XCTAssertEqual(blocked.projectedFree, (blocked.availableBytes ?? 0) - blocked.requiredBytes)
        XCTAssertGreaterThan(relaxed.immediateFree ?? 0, blocked.immediateFree ?? 0)
    }
    func testResumablePartialReducesRequiredSpace() throws {
        let fs = try TestFiles()
        let source = try fs.file("source/a", Data(repeating: 0x62, count: 1_000_000))
        let dest = try fs.directory("dest")
        let manifest = try ManifestBuilder().build([SourceSelection(root: source)])
        let entry = manifest.entries[0]
        let partialName = ".copycard-\(entry.id.uuidString)-probe.partial"
        try Data(repeating: 0x62, count: 600_000).write(to: dest.appendingPathComponent(partialName))
        var job = TransferJob(manifest: manifest, destination: dest, destinationVolume: VolumeInfo(id: "test", root: fs.root, immediateFree: 100_000_000))
        job.results[entry.id] = FileCopyResult(entryID: entry.id, status: .paused, temporaryName: partialName)
        XCTAssertEqual(Preflight.resumablePartialBytes(job: job)[entry.id], 600_000)
        let full = try Preflight.remainingWriteBytes(manifest: manifest, destination: dest)
        let resumed = try Preflight.remainingWriteBytes(manifest: manifest, destination: dest, resumableBytes: Preflight.resumablePartialBytes(job: job))
        XCTAssertEqual(full, 1_000_000)
        XCTAssertEqual(resumed, 400_000)
        // A partial that does not belong to this entry must never be credited.
        var foreign = job
        foreign.results[entry.id] = FileCopyResult(entryID: entry.id, status: .paused, temporaryName: ".copycard-\(UUID().uuidString)-x.partial")
        XCTAssertTrue(Preflight.resumablePartialBytes(job: foreign).isEmpty)
    }
    func testIncompleteJobsKeepReservationAndAreNamedForRelease() throws {
        let fs = try TestFiles()
        var job = try testJob(fs)
        let volume = testVolume(fs)
        job.destinationVolume = volume
        for state in [JobState.running, .pending, .queued] {
            job.state = state
            XCTAssertGreaterThan(try Preflight.reservedBytes(jobs: [job], volumeID: volume.id), 0, state.rawValue)
        }
        for state in [JobState.paused, .needsAttention] {
            job.state = state
            let breakdown = try Preflight.reservedBreakdown(jobs: [job], volumeID: volume.id)
            XCTAssertGreaterThan(breakdown.bytes, 0, state.rawValue)
            XCTAssertEqual(breakdown.tasks.first?.state, state)
            XCTAssertEqual(breakdown.tasks.first?.name, job.displayName)
        }
        for state in [JobState.cancelled, .completed] {
            job.state = state
            XCTAssertEqual(try Preflight.reservedBytes(jobs: [job], volumeID: volume.id), 0, state.rawValue)
        }
    }
    func testReclaimableCapacityIsUsedLikeFinder() throws {
        let fs = try TestFiles(); let file = try fs.file("source/a", Data(repeating: 0x62, count: 1_000_000))
        let manifest = try ManifestBuilder().build([SourceSelection(root: file)])
        let dest = fs.root.appendingPathComponent("dest")
        // Finder counts purgeable APFS space as available; a copy must not be blocked by the lower statfs number.
        let preflight = Preflight { _ in VolumeInfo(id: "test", root: fs.root, immediateFree: 10_000_000, importantCapacity: 10_000_000_000) }
        let check = try preflight.check(manifest: manifest, destination: dest)
        XCTAssertTrue(check.canStart, check.blockers.joined())
        XCTAssertEqual(check.availableBytes, 10_000_000_000)
        XCTAssertGreaterThan(check.immediateFree ?? 0, 0)
        XCTAssertFalse(check.warnings.isEmpty)
    }
    func testFailureResultKeepsMessageVisible() {
        let failure = PreflightResult.failure("空间与路径检查失败，请重试：模拟错误")
        XCTAssertFalse(failure.canStart)
        XCTAssertEqual(failure.spaceShortfall, 0)
        XCTAssertEqual(failure.blockers.count, 1)
    }
    func testReadOnlyAndFileSizeLimits() throws {
        let fs = try TestFiles(); let f = try fs.file("card/a")
        let m = try ManifestBuilder().build([SourceSelection(root: f)])
        let dest = fs.root.appendingPathComponent("dest")
        XCTAssertFalse(try checker(fs.root, readOnly: true).check(manifest: m, destination: dest).canStart)
        XCTAssertFalse(try checker(fs.root, maxSize: 2).check(manifest: m, destination: dest).canStart)
    }
}
