import XCTest
@testable import CopyCore

final class SourceSnapshotTests: XCTestCase {
    func testCaseMatchingUsesBothManifestsAndRespectsNestedSensitiveVolumes() throws {
        let fs = try TestFiles()
        var card = testVolume(fs)
        card.caseSensitive = false
        var sensitive = testVolume(fs, id: "sensitive")
        sensitive.root = fs.root.appendingPathComponent("nested")
        let file = try fs.file("private/DATABASE/index")
        var original = try ManifestBuilder().build([SourceSelection(root: file)])
        original.volumes = [card]
        original.entries[0].relativePath = "private/DATABASE/index"
        var scanned = original
        scanned.volumes = []
        scanned.entries[0].id = UUID()
        scanned.entries[0].sourceURL = fs.root.appendingPathComponent("PRIVATE/DATABASE/index")
        scanned.entries[0].relativePath = "PRIVATE/DATABASE/index"
        for (before, after) in [(original, scanned), (scanned, original)] {
            XCTAssertTrue(SourceSnapshot.diff(original: before, current: after, excluded: []).isEmpty)
            let job = TransferJob(manifest: before, destination: fs.root, destinationVolume: testVolume(fs))
            let plan = try RescanPlan(job: job, scanned: after)
            XCTAssertTrue(plan.added.isEmpty && plan.removed.isEmpty && plan.changed.isEmpty)
            XCTAssertEqual(plan.manifest.entries.first?.id, before.entries[0].id)
            XCTAssertEqual(plan.manifest.entries.first?.relativePath, before.entries[0].relativePath)
        }
        original.volumes.append(sensitive)
        original.entries[0].sourceURL = sensitive.root.appendingPathComponent(original.entries[0].relativePath)
        scanned.entries[0].sourceURL = sensitive.root.appendingPathComponent(scanned.entries[0].relativePath)
        let diff = SourceSnapshot.diff(original: original, current: scanned, excluded: [])
        XCTAssertEqual(diff.removed, ["private/DATABASE/index"])
        XCTAssertEqual(diff.added, ["PRIVATE/DATABASE/index"])
    }

    func testRescanNewEntryInheritsCaseRenamedParentSpelling() throws {
        let fs = try TestFiles()
        var card = testVolume(fs)
        card.caseSensitive = false
        _ = try fs.file("private/DATABASE/a", Data("a".utf8))
        var original = try ManifestBuilder().build([SourceSelection(root: try fs.directory("private"))])
        original.volumes = [card]
        let lowerDir = fs.root.appendingPathComponent("private").path
        let upperDir = fs.root.appendingPathComponent("PRIVATE").path
        var scanned = original
        for i in scanned.entries.indices {
            scanned.entries[i].id = UUID()
            let oldPath = scanned.entries[i].sourceURL.path
            if oldPath.hasPrefix(lowerDir) {
                scanned.entries[i].sourceURL = URL(fileURLWithPath: upperDir + oldPath.dropFirst(lowerDir.count))
            }
            scanned.entries[i].relativePath = scanned.entries[i].relativePath.replacingOccurrences(of: "private", with: "PRIVATE")
        }
        // Simulate `private/DATABASE/b` being new while the parent directory was only case-renamed.
        var newB = try XCTUnwrap(original.entries.first { $0.kind == .file && $0.relativePath.hasSuffix("/a") })
        newB.id = UUID(); newB.relativePath = "PRIVATE/DATABASE/b"; newB.sourceURL = URL(fileURLWithPath: upperDir + "/DATABASE/b")
        scanned.entries.append(newB)
        let job = TransferJob(manifest: original, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        let plan = try RescanPlan(job: job, scanned: scanned)
        XCTAssertTrue(plan.removed.isEmpty)
        XCTAssertTrue(plan.changed.isEmpty)
        XCTAssertFalse(plan.added.isEmpty)
        let paths = plan.manifest.entries.map(\.relativePath)
        XCTAssertTrue(paths.contains("private/DATABASE/b"), "\(paths)")
        XCTAssertFalse(paths.contains { $0.hasPrefix("PRIVATE/") }, "new entries must inherit the confirmed parent spelling: \(paths)")
    }
    func testRescanKeepsSameNamedRootsSeparateWhenCanonicalizingCase() throws {
        let fs = try TestFiles()
        var card = testVolume(fs)
        card.caseSensitive = false
        _ = try fs.file("A/private/a", Data("a".utf8))
        _ = try fs.file("B/PRIVATE/b", Data("b".utf8))
        let rootA = try fs.directory("A/private"), rootB = try fs.directory("B/PRIVATE")
        var original = try ManifestBuilder().build([SourceSelection(root: rootA), SourceSelection(root: rootB)])
        original.volumes = [card]
        // Keep URLs in the same raw spelling as the volume root (tests should not depend on /var symlink forms).
        let baseA = fs.root.appendingPathComponent("A/private").path
        let upperA = fs.root.appendingPathComponent("A/PRIVATE").path
        let baseB = fs.root.appendingPathComponent("B/PRIVATE").path
        for i in original.entries.indices {
            let rel = original.entries[i].relativePath
            if rel == "private" || rel.hasPrefix("private/") {
                original.entries[i].sourceURL = URL(fileURLWithPath: baseA + String(rel.dropFirst("private".count)))
            } else if rel == "PRIVATE" || rel.hasPrefix("PRIVATE/") {
                original.entries[i].sourceURL = URL(fileURLWithPath: baseB + String(rel.dropFirst("PRIVATE".count)))
            }
        }
        let fileA = try XCTUnwrap(original.entries.first { $0.kind == .file && $0.relativePath == "private/a" })
        var scanned = original
        for i in scanned.entries.indices where scanned.entries[i].relativePath == "private" || scanned.entries[i].relativePath.hasPrefix("private/") {
            scanned.entries[i].id = UUID()
            scanned.entries[i].sourceURL = URL(fileURLWithPath: scanned.entries[i].sourceURL.path.replacingOccurrences(of: baseA, with: upperA))
            scanned.entries[i].relativePath = "PRIVATE" + scanned.entries[i].relativePath.dropFirst("private".count)
        }
        var newC = fileA
        newC.id = UUID(); newC.relativePath = "PRIVATE/c"; newC.sourceURL = URL(fileURLWithPath: upperA + "/c")
        scanned.entries.append(newC)
        let job = TransferJob(manifest: original, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        let plan = try RescanPlan(job: job, scanned: scanned)
        XCTAssertTrue(plan.removed.isEmpty); XCTAssertTrue(plan.changed.isEmpty)
        let paths = plan.manifest.entries.map(\.relativePath)
        XCTAssertTrue(paths.contains("private/c"), "\(paths)")
        XCTAssertFalse(paths.contains("PRIVATE/c"), "A's new file must not inherit B's directory spelling: \(paths)")
        XCTAssertTrue(paths.contains("PRIVATE/b"), "\(paths)")
    }
    func testRescanAndSnapshotIgnoreOnlyDirectoryAndEmptyFileIdentityChanges() throws {
        let fs = try TestFiles(), source = try fs.directory("SONY")
        try fs.file("SONY/SONYCARD.IND", Data())
        try fs.file("SONY/clip.mp4")
        let original = try ManifestBuilder().build([SourceSelection(root: source)])
        var scanned = original
        scanned.entries = original.entries.map { entry in
            var updated = entry
            updated.id = UUID()
            updated.fingerprint.inode &+= 1
            return updated
        }
        let diff = SourceSnapshot.diff(original: original, current: scanned, excluded: [])
        XCTAssertEqual(diff.changed, ["SONY/clip.mp4"])
        let job = TransferJob(manifest: original, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        let plan = try RescanPlan(job: job, scanned: scanned)
        XCTAssertEqual(plan.changed, ["SONY/clip.mp4"])
        for (before, after) in zip(original.entries, plan.manifest.entries) {
            XCTAssertEqual(before.id == after.id, before.relativePath != "SONY/clip.mp4")
        }
        let index = try XCTUnwrap(scanned.entries.firstIndex { $0.relativePath == "SONY/SONYCARD.IND" })
        scanned.entries[index].kind = .directory
        XCTAssertEqual(SourceSnapshot.diff(original: original, current: scanned, excluded: []).changed,
                       ["SONY/SONYCARD.IND", "SONY/clip.mp4"])
    }

    func testDetectsNewDeletedAndModifiedFiles() throws {
        let fs = try TestFiles(), source = try fs.directory("source")
        let file = try fs.file("source/a", Data("a".utf8))
        let builder = ManifestBuilder(), selection = [SourceSelection(root: source)]
        let original = try builder.build(selection)
        XCTAssertFalse(SourceSnapshot.hasChanges(original: original, current: try builder.build(selection), excluded: []))
        _ = try fs.file("source/b")
        XCTAssertTrue(SourceSnapshot.hasChanges(original: original, current: try builder.build(selection), excluded: []))
        let withExtra = try builder.build(selection)
        try FileManager.default.removeItem(at: source.appendingPathComponent("b"))
        XCTAssertTrue(SourceSnapshot.hasChanges(original: withExtra, current: try builder.build(selection), excluded: []))
        try Data("changed".utf8).write(to: file)
        XCTAssertTrue(SourceSnapshot.hasChanges(original: original, current: try builder.build(selection), excluded: []))
    }
    func testSourceAdditionsDoNotBlockCompletedCopyScope() throws {
        let fs = try TestFiles(), source = try fs.directory("source")
        _ = try fs.file("source/a", Data("a".utf8))
        let builder = ManifestBuilder(), selection = [SourceSelection(root: source)]
        let original = try builder.build(selection)
        _ = try fs.file("source/new")
        let diff = SourceSnapshot.diff(original: original, current: try builder.build(selection), excluded: [])
        XCTAssertEqual(diff.added.count, 1)
        XCTAssertTrue(diff.removed.isEmpty && diff.changed.isEmpty && !diff.volumesChanged)
        XCTAssertFalse(diff.blocksCompletion, "new files outside the original selection must not fail the copied scope")
        XCTAssertTrue(SourceSnapshot.hasChanges(original: original, current: try builder.build(selection), excluded: []))
    }
    func testRescanPreservesUnchangedIDsAndReportsChanges() throws {
        let fs = try TestFiles(), source = try fs.directory("source")
        _ = try fs.file("source/keep", Data("keep".utf8))
        let changed = try fs.file("source/change", Data("old".utf8))
        let deleted = try fs.file("source/deleted")
        let selection = [SourceSelection(root: source)], builder = ManifestBuilder()
        let original = try builder.build(selection), target = try fs.directory("target")
        let job = TransferJob(manifest: original, destination: target, destinationVolume: testVolume(fs))
        try Data("new content".utf8).write(to: changed)
        try FileManager.default.removeItem(at: deleted)
        _ = try fs.file("source/new")
        let plan = try RescanPlan(job: job, scanned: builder.build(selection))
        let before = try XCTUnwrap(original.entries.first { $0.sourceURL.lastPathComponent == "keep" })
        let after = try XCTUnwrap(plan.manifest.entries.first { $0.sourceURL.lastPathComponent == "keep" })
        XCTAssertEqual(before.id, after.id)
        XCTAssertTrue(plan.added.contains { $0.hasSuffix("/new") })
        XCTAssertTrue(plan.removed.contains { $0.hasSuffix("/deleted") })
        XCTAssertTrue(plan.changed.contains { $0.hasSuffix("/change") })
    }
    func testRescannedTaskRetainsPartialIdentityAndRejectsStalePlan() async throws {
        let fs = try TestFiles(), source = try fs.directory("source"), file = try fs.file("source/a")
        let target = try fs.directory("target"), builder = ManifestBuilder()
        let original = try builder.build([SourceSelection(root: source)])
        let volume = try VolumeInspector().inspect(target)
        var job = TransferJob(manifest: original, destination: target, destinationVolume: volume)
        let entry = try XCTUnwrap(original.entries.first { $0.sourceURL.lastPathComponent == file.lastPathComponent && $0.kind == .file })
        job.results[entry.id] = FileCopyResult(entryID: entry.id, status: .paused, temporaryName: ".copycard-\(entry.id.uuidString)-saved.partial")
        let q = try TransferQueue(store: JobStore(directory: try fs.directory("state")))
        try await q.enqueue(job); try await q.cancel(id: job.id)
        _ = try fs.file("source/new")
        let plan = try RescanPlan(job: job, scanned: builder.build(original.selections))
        try await q.applyRescan(id: job.id, plan: plan)
        let snapshot = await q.snapshot(), updated = try XCTUnwrap(snapshot.jobs.first)
        XCTAssertEqual(updated.state, .pending)
        XCTAssertEqual(updated.results[entry.id]?.temporaryName, ".copycard-\(entry.id.uuidString)-saved.partial")
        XCTAssertEqual(updated.requiresReverification, true)
        do { try await q.applyRescan(id: job.id, plan: plan); XCTFail("stale plan should be rejected") } catch { }
        try await q.closeSession()
    }
    func testRescanContinuesWithoutOverwritingDifferentExistingFile() async throws {
        let fs = try TestFiles(), source = try fs.directory("source"), file = try fs.file("source/a", Data("old".utf8))
        let target = try fs.directory("target"), builder = ManifestBuilder()
        let original = try builder.build([SourceSelection(root: source)])
        var job = TransferJob(manifest: original, destination: target, destinationVolume: try VolumeInspector().inspect(target))
        job.collisionPolicy = .preserve
        let q = try TransferQueue(store: JobStore(directory: try fs.directory("state")))
        try await q.enqueue(job); try await q.cancel(id: job.id)
        try Data("new source".utf8).write(to: file)
        let existing = try fs.file("target/source/a", Data("old target".utf8))
        let plan = try RescanPlan(job: job, scanned: builder.build(original.selections))
        try await q.applyRescan(id: job.id, plan: plan); try await q.start(ids: [job.id])
        var state: JobState = .running
        for _ in 0..<500 {
            let snapshot = await q.snapshot(); state = try XCTUnwrap(snapshot.jobs.first?.state)
            if state != .running && state != .queued { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(state, .needsAttention)
        XCTAssertEqual(try Data(contentsOf: existing), Data("old target".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("new source".utf8))
        try await q.closeSession()
    }
    func testExplicitExcludePreservesFilesAndRecordsUnverifiedExclusion() async throws {
        let fs = try TestFiles(), source = try fs.directory("source")
        let conflictSource = try fs.file("source/a", Data("source".utf8))
        _ = try fs.file("source/b", Data("other".utf8))
        let target = try fs.directory("target"), oldTarget = try fs.file("target/source/a", Data("different".utf8))
        let original = try ManifestBuilder().build([SourceSelection(root: source)])
        var job = TransferJob(manifest: original, destination: target, destinationVolume: try VolumeInspector().inspect(target))
        let entry = try XCTUnwrap(original.entries.first { $0.sourceURL.lastPathComponent == "a" })
        job.results[entry.id] = FileCopyResult(entryID: entry.id, status: .conflict, message: "不同")
        let q = try TransferQueue(store: JobStore(directory: try fs.directory("state")))
        try await q.enqueue(job); try await q.cancel(id: job.id); try await q.excludeProblem(jobID: job.id, entryID: entry.id)
        let pendingSnapshot = await q.snapshot()
        var updated = try XCTUnwrap(pendingSnapshot.jobs.first)
        XCTAssertEqual(updated.state, .pending); XCTAssertEqual(updated.excludedCount, 1)
        XCTAssertNil(updated.manifest.entries.first { $0.id == entry.id })
        try await q.start(ids: [job.id])
        for _ in 0..<500 {
            let snapshot = await q.snapshot()
            updated = try XCTUnwrap(snapshot.jobs.first)
            if updated.state != .running && updated.state != .queued { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(updated.state, .completed)
        XCTAssertTrue(updated.completionLabel.contains("未复制、未校验"))
        XCTAssertEqual(try Data(contentsOf: conflictSource), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: oldTarget), Data("different".utf8))
        try await q.closeSession()
    }
    func testExcludingEveryFileNeverClaimsVerificationPassed() async throws {
        let fs = try TestFiles(), source = try fs.directory("source")
        _ = try fs.file("source/a", Data("source".utf8))
        let target = try fs.directory("target"), original = try ManifestBuilder().build([SourceSelection(root: source)])
        var job = TransferJob(manifest: original, destination: target, destinationVolume: try VolumeInspector().inspect(target))
        let entry = try XCTUnwrap(original.entries.first { $0.kind == .file })
        job.results[entry.id] = FileCopyResult(entryID: entry.id, status: .conflict, message: "不同")
        let q = try TransferQueue(store: JobStore(directory: try fs.directory("state")))
        try await q.enqueue(job); try await q.cancel(id: job.id); try await q.excludeProblem(jobID: job.id, entryID: entry.id)
        try await q.start(ids: [job.id])
        var state: JobState = .running
        for _ in 0..<500 {
            let snapshot = await q.snapshot(); state = try XCTUnwrap(snapshot.jobs.first?.state)
            if state != .running && state != .queued { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let snapshot = await q.snapshot()
        XCTAssertEqual(state, .needsAttention)
        XCTAssertTrue(snapshot.jobs.first?.message?.contains("没有文件通过校验") == true)
        try await q.closeSession()
    }
}
