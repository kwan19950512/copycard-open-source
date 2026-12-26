import XCTest
@testable import CopyCore

final class ResumeModesTests: XCTestCase {
    private func queue(_ fs: TestFiles, id: String = "test-volume") throws -> TransferQueue {
        try TransferQueue(store: JobStore(directory: fs.root.appendingPathComponent("state")), inspect: { _ in testVolume(fs, id: id) })
    }
    private func finished(_ queue: TransferQueue, id: UUID) async throws -> TransferJob {
        for _ in 0..<400 {
            if let job = await queue.snapshot().jobs.first(where: { $0.id == id }), job.state != .running && job.state != .queued { return job }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw CopyProblem.invalid("测试任务未在时限内完成")
    }

    func testQuickResumeAppliesPrefixToNewConflicts() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        try fs.file("target/a/a", Data("target-different".utf8))
        try await q.enqueue(job); try await q.pause(id: job.id)
        try await q.start(ids: [job.id], skipVerified: true)
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed, "resume must use the same auto-prefix collision handling as a fresh copy")
        let names = try FileManager.default.contentsOfDirectory(atPath: done.destination.path)
        XCTAssertTrue(names.contains("a"))
        XCTAssertFalse(names.filter { $0 != "a" && $0.hasSuffix("a") }.isEmpty, "\(names)")
        XCTAssertEqual(try Data(contentsOf: done.destination.appendingPathComponent("a")), Data("target-different".utf8))
        try await q.closeSession()
    }
    func testManualRescanKeepsFixedGroupScope() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let root = try fs.directory("source/dir")
        try fs.file("source/dir/a", Data("a".utf8)); try fs.file("source/dir/other-group", Data("b".utf8))
        var full = try ManifestBuilder().build([SourceSelection(root: root)])
        full.volumes = [testVolume(fs, devices: ["reader"])]
        var job = TransferJob(manifest: full, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        job.manifest.entries = full.entries.filter { $0.relativePath == "dir" || $0.relativePath == "dir/a" }
        job.adoptsSourceAdditions = false
        try await q.enqueue(job); try await q.cancel(id: job.id)
        let plan = try RescanPlan(job: job, scanned: full)
        try await q.applyRescan(id: job.id, plan: plan)
        let snapshot = await q.snapshot()
        let updated = try XCTUnwrap(snapshot.jobs.first)
        XCTAssertEqual(Set(updated.manifest.entries.map(\.relativePath)), ["dir", "dir/a"])
        XCTAssertFalse(updated.manifest.entries.contains { $0.relativePath == "dir/other-group" })
        try await q.closeSession()
    }
    func testGroupedJobDoesNotAdoptNewSourceFiles() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let root = try fs.directory("source/dir")
        try fs.file("source/dir/a", Data("a".utf8))
        var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
        manifest.volumes = [testVolume(fs, devices: ["reader"])]
        var job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        job.adoptsSourceAdditions = false
        try await q.enqueue(job)
        _ = try fs.file("source/dir/other-group.mp4")
        try await q.start(ids: [job.id])
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: done.destination.appendingPathComponent("dir/other-group.mp4").path),
                       "AI-grouped jobs must keep their confirmed scope")
        try await q.closeSession()
    }
    func testOneBatchTwoCardsSameStructureWithPrefixPolicies() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        func makeJob(_ source: String, _ data: Data) throws -> TransferJob {
            try fs.file("source/\(source)/dir/a", data)
            let root = fs.root.appendingPathComponent("source/\(source)/dir")
            var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
            var volume = testVolume(fs, devices: ["disk-test"]); volume.name = "卡\(source.uppercased())"
            manifest.volumes = [volume]
            var job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs, devices: ["disk-test"]))
            job.collisionPolicy = .prefix
            return job
        }
        let a = try makeJob("a", Data("first".utf8)), b = try makeJob("b", Data("second".utf8))
        try await q.enqueueValidatedBatch([a, b])
        try await q.start(ids: [a.id, b.id])
        let doneA = try await finished(q, id: a.id), doneB = try await finished(q, id: b.id)
        XCTAssertEqual(doneA.state, .completed); XCTAssertEqual(doneB.state, .completed)
        let names = try FileManager.default.contentsOfDirectory(atPath: doneA.destination.appendingPathComponent("dir").path)
        let media = names.filter { $0 == "a" || $0.hasPrefix("卡B_") }
        XCTAssertEqual(media.count, 2, "\(names)")
        XCTAssertTrue(media.contains("a"))
        XCTAssertTrue(media.contains { $0.hasPrefix("卡B_") }, "\(names)")
        try await q.closeSession()
    }
    func testSameNameDifferentContentSavesPrefixedCopy() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        func makeJob(_ source: String, _ data: Data, policy: CollisionPolicy?) throws -> TransferJob {
            try fs.file("source/\(source)/dir/a", data)
            let root = fs.root.appendingPathComponent("source/\(source)/dir")
            var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
            var volume = testVolume(fs, devices: ["disk-test"]); volume.name = "卡\(source.uppercased())"
            manifest.volumes = [volume]
            var job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs, devices: ["disk-test"]))
            job.collisionPolicy = policy
            return job
        }
        let first = try makeJob("a", Data("first".utf8), policy: nil)
        let second = try makeJob("b", Data("second".utf8), policy: .prefix)
        try await q.enqueue(first); try await q.enqueue(second)
        try await q.start(ids: [first.id, second.id])
        let doneA = try await finished(q, id: first.id)
        let doneB = try await finished(q, id: second.id)
        XCTAssertEqual(doneA.state, .completed)
        XCTAssertEqual(doneB.state, .completed)
        XCTAssertEqual(try Data(contentsOf: doneB.destination.appendingPathComponent("dir/a")), Data("first".utf8))
        let entry = try XCTUnwrap(doneB.manifest.entries.first { $0.kind == .file })
        let targetPath = try XCTUnwrap(doneB.results[entry.id]?.targetRelativePath)
        XCTAssertTrue(targetPath.contains("卡B_"), targetPath)
        XCTAssertEqual(try Data(contentsOf: doneB.destination.appendingPathComponent(targetPath)), Data("second".utf8))
        let mhl = try String(contentsOf: try XCTUnwrap(doneB.reportPaths.first { $0.pathExtension == "mhl" }))
        XCTAssertTrue(mhl.contains("卡B_a"), "MHL paths are rebased inside the single-folder report directory")
        XCTAssertFalse(mhl.contains("dir/卡B_a"))
        // A full re-check must follow the recorded prefixed target instead of conflicting again.
        try await q.reverify(id: second.id)
        let reverified = try await finished(q, id: second.id)
        XCTAssertEqual(reverified.state, .completed)
        XCTAssertEqual(reverified.results[entry.id]?.targetRelativePath, targetPath)
        try await q.closeSession()
    }
    func testNewSourceFileAfterEnqueueStillCompletesCopiedScope() async throws {
        let fs = try TestFiles()
        let q = try TransferQueue(store: JobStore(directory: fs.root.appendingPathComponent("state")))
        let root = try fs.directory("source/dir")
        try fs.file("source/dir/a", Data("a".utf8))
        var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
        manifest.volumes = [try VolumeInspector().inspect(root)]
        let destination = try fs.directory("target")
        let job = TransferJob(manifest: manifest, destination: destination, destinationVolume: try VolumeInspector().inspect(destination))
        try await q.enqueue(job)
        _ = try fs.file("source/dir/new-file.mp4")
        try await q.start(ids: [job.id])
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: done.destination.appendingPathComponent("dir/new-file.mp4").path),
                      "new files under a selected folder must be copied before the task completes")
        try await q.closeSession()
    }
    func testMetadataConflictDoesNotBlockCompletion() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let root = try fs.directory("source/dir")
        try fs.file("source/dir/keep.mp4", Data("media".utf8))
        try fs.file("source/dir/.DS_Store", Data("source-meta".utf8))
        var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
        manifest.volumes = [testVolume(fs, devices: ["reader"])]
        let job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        try fs.file("target/dir/.DS_Store", Data("target-meta".utf8))
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.excludedCount, 1, "macOS metadata conflict is recorded as excluded, not a failed task")
        XCTAssertEqual(try Data(contentsOf: done.destination.appendingPathComponent("dir/.DS_Store")), Data("target-meta".utf8))
        try await q.closeSession()
    }

    private func preparedQuickResume(_ fs: TestFiles, q: TransferQueue) async throws -> (TransferJob, URL) {
        let job = try testJob(fs)
        let entry = try XCTUnwrap(job.manifest.entries.first(where: { $0.kind == .file }))
        let target = job.destination.appendingPathComponent(entry.relativePath)
        try fs.file("target/a/" + entry.relativePath, Data("BBB".utf8))
        var seeded = job
        seeded.collisionPolicy = .preserve
        seeded.results[entry.id] = FileCopyResult(entryID: entry.id, status: .copiedVerified, digest: "seed")
        try await q.enqueue(seeded); try await q.pause(id: seeded.id)
        return (seeded, target)
    }

    func testQuickResumeSkipsVerifiedFilesWithoutReadingThem() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let (job, target) = try await preparedQuickResume(fs, q: q)
        try await q.start(ids: [job.id], skipVerified: true)
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        // Source "abc" and target "BBB" differ, but quick resume only checks existence and size.
        XCTAssertEqual(try Data(contentsOf: target), Data("BBB".utf8))
        try await q.closeSession()
    }

    func testFullResumeReverifiesAndSurfacesConflict() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let (job, _) = try await preparedQuickResume(fs, q: q)
        try await q.start(ids: [job.id], skipVerified: false)
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .needsAttention)
        XCTAssertEqual(done.results.values.first?.status, .conflict)
        try await q.closeSession()
    }

    func testReverifyCompletedTaskAcceptsReplacedEmptyIndex() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let file = try fs.file("SONY/SONYCARD.IND", Data())
        var manifest = try ManifestBuilder().build([SourceSelection(root: file)])
        manifest.volumes = [testVolume(fs, devices: ["reader"])]
        let job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        let entry = try XCTUnwrap(manifest.entries.first)
        try await q.enqueue(job)
        try await q.start(ids: [job.id])
        let completed = try await finished(q, id: job.id)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.results[entry.id]?.status, .copiedVerified)

        try FileManager.default.moveItem(at: file, to: fs.root.appendingPathComponent("old-index"))
        try Data().write(to: file)
        XCTAssertNotEqual(try FileFingerprint.read(file).1.inode, entry.fingerprint.inode)
        try await q.reverify(id: job.id)
        let verified = try await finished(q, id: job.id)
        XCTAssertEqual(verified.state, .completed)
        XCTAssertEqual(verified.results[entry.id]?.status, .existingVerified)
        try await q.closeSession()
    }

    func testSourceValidationRejectsMissingReclassifiedOrResizedEmptyFileAndReplacedMedia() async throws {
        let fs = try TestFiles(), target = try fs.directory("target")
        let file = try fs.file("source/index", Data())
        let media = try fs.file("source/clip")
        let manifest = try ManifestBuilder().build([SourceSelection(root: file), SourceSelection(root: media)])
        let index = try XCTUnwrap(manifest.entries.first { $0.size == 0 })
        let clip = try XCTUnwrap(manifest.entries.first { $0.size > 0 })
        let engine = CopyEngine()
        func assertRejected(_ entry: ManifestEntry, line: UInt = #line) async {
            let result = await engine.copy(entry: entry, destination: target, algorithm: .xxh64)
            XCTAssertEqual(result.status, .failed, line: line)
        }
        try FileManager.default.moveItem(at: file, to: fs.root.appendingPathComponent("old-index"))
        await assertRejected(index)
        try fs.directory("source/index")
        await assertRejected(index)
        try FileManager.default.moveItem(at: file, to: fs.root.appendingPathComponent("old-directory"))
        try fs.file("source/index", Data([1]))
        await assertRejected(index)
        try FileManager.default.moveItem(at: media, to: fs.root.appendingPathComponent("old-clip"))
        try fs.file("source/clip")
        await assertRejected(clip)
    }

    func testReverifyReportsNewSourceFilesWithoutCopyingThem() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let root = try fs.directory("source/dir")
        try fs.file("source/dir/a", Data("a".utf8))
        var manifest = try ManifestBuilder().build([SourceSelection(root: root)])
        manifest.volumes = [testVolume(fs, devices: ["reader"])]
        let job = TransferJob(manifest: manifest, destination: try fs.directory("target"), destinationVolume: testVolume(fs))
        let entry = try XCTUnwrap(manifest.entries.first { $0.kind == .file })
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let completed = try await finished(q, id: job.id)
        XCTAssertEqual(completed.state, .completed)
        _ = try fs.file("source/dir/b", Data("b".utf8))
        try await q.reverify(id: job.id)
        let reverified = try await finished(q, id: job.id)
        XCTAssertEqual(reverified.state, .needsAttention)
        XCTAssertTrue(reverified.message?.contains("来源新增了 1 项") == true, reverified.message ?? "")
        XCTAssertEqual(reverified.results[entry.id]?.status, .existingVerified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: reverified.destination.appendingPathComponent("dir/b").path),
                       "full reverify reports new source files but must not copy them")
        try await q.closeSession()
    }
    func testReverifyCompletedTaskDetectsChangedTargetAndAppendsReport() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let completed = try await finished(q, id: job.id)
        XCTAssertEqual(completed.state, .completed)
        let entry = try XCTUnwrap(completed.manifest.entries.first(where: { $0.kind == .file }))
        let target = completed.destination.appendingPathComponent(entry.relativePath)
        try Data("changed".utf8).write(to: target)
        try await q.reverify(id: job.id)
        let reverified = try await finished(q, id: job.id)
        XCTAssertEqual(reverified.state, .needsAttention)
        XCTAssertEqual(reverified.results[entry.id]?.status, .conflict)
        let reports = try FileManager.default.contentsOfDirectory(atPath: completed.destination.appendingPathComponent("拷贝校验报告").path)
            .filter { $0.hasSuffix(".txt") }
        XCTAssertEqual(reports.count, 2, "re-verification must append a new report instead of overwriting the first")
        try await q.closeSession()
    }

    func testAlgorithmCanOnlyChangeBeforeStart() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        try await q.enqueue(job)
        try await q.setAlgorithm(id: job.id, algorithm: .md5)
        let snapshot = await q.snapshot()
        XCTAssertEqual(snapshot.jobs.first?.algorithm, .md5)
        try await q.start(ids: [job.id])
        _ = try await finished(q, id: job.id)
        do { try await q.setAlgorithm(id: job.id, algorithm: .xxh64); XCTFail("started task must reject algorithm change") } catch {}
        try await q.closeSession()
    }

    func testResolveConflictsCompletesAndKeepsTarget() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        var job = try testJob(fs)
        job.collisionPolicy = .preserve
        try fs.file("target/a/a", Data("target-different".utf8))
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let conflicted = try await finished(q, id: job.id)
        XCTAssertEqual(conflicted.state, .needsAttention)
        try await q.resolveConflicts(id: job.id)
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.excludedCount, 1)
        XCTAssertEqual(try Data(contentsOf: done.destination.appendingPathComponent("a")), Data("target-different".utf8))
        try await q.closeSession()
    }
}

extension ResumeModesTests {
    func testFinishOnlyTrustsRecordWithoutCheckingTarget() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let (job, target) = try await preparedQuickResume(fs, q: q)
        try FileManager.default.removeItem(at: target)
        try await q.finishOnly(id: job.id)
        let done = try await finished(q, id: job.id)
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.completedWithoutVerification, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        try await q.closeSession()
    }

    func testQuickCheckPassesWithoutReadingSource() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let completed = try await finished(q, id: job.id)
        let entry = try XCTUnwrap(completed.manifest.entries.first(where: { $0.kind == .file }))
        // Source changes with the same size; quick check must still pass because it only inspects the target.
        try Data("xyz".utf8).write(to: entry.sourceURL)
        try await q.quickCheck(id: job.id)
        let checked = try await finished(q, id: job.id)
        XCTAssertEqual(checked.state, .completed)
        XCTAssertNotNil(checked.lastQuickVerificationAt)
        XCTAssertTrue(checked.message?.contains("快速复核通过") == true)
        XCTAssertEqual(checked.completedWithoutVerification, false)
        try await q.closeSession()
    }

    func testQuickCheckDetectsMissingTarget() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        try await q.enqueue(job); try await q.start(ids: [job.id])
        let completed = try await finished(q, id: job.id)
        let entry = try XCTUnwrap(completed.manifest.entries.first(where: { $0.kind == .file }))
        try FileManager.default.removeItem(at: completed.destination.appendingPathComponent(entry.relativePath))
        try await q.quickCheck(id: job.id)
        let checked = try await finished(q, id: job.id)
        XCTAssertEqual(checked.state, .needsAttention)
        XCTAssertTrue(checked.message?.contains("快速复核未通过") == true)
        XCTAssertEqual(checked.results[entry.id]?.status, .failed)
        try await q.closeSession()
    }

    func testFullReverifyClearsUnverifiedCompletionFlag() async throws {
        let fs = try TestFiles(), q = try queue(fs)
        let job = try testJob(fs)
        let entry = try XCTUnwrap(job.manifest.entries.first(where: { $0.kind == .file }))
        try fs.file("target/a/" + entry.relativePath, Data("abc".utf8))
        var seeded = job
        seeded.collisionPolicy = .preserve
        seeded.results[entry.id] = FileCopyResult(entryID: entry.id, status: .copiedVerified, digest: "seed")
        try await q.enqueue(seeded); try await q.pause(id: seeded.id)
        try await q.finishOnly(id: seeded.id)
        let done = try await finished(q, id: seeded.id)
        XCTAssertEqual(done.completedWithoutVerification, true)
        try await q.reverify(id: seeded.id)
        let reverified = try await finished(q, id: seeded.id)
        XCTAssertEqual(reverified.state, .completed)
        XCTAssertEqual(reverified.completedWithoutVerification, false)
        try await q.closeSession()
    }
}
