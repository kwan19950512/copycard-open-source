import XCTest
@testable import CopyCore

final class StartupPerformanceTests: XCTestCase {
    func testSpaceIsReadAfterOtherRunningJobsReservation() throws {
        let fs = try TestFiles(); var job = try testJob(fs, name: "new"), peer = try testJob(fs, name: "other")
        var volume = testVolume(fs); volume.immediateFree = 67_108_864 + 4
        job.destinationVolume = volume; peer.destinationVolume = volume; peer.state = .running
        XCTAssertThrowsError(try StartupPreparation.check(job: job, activeJobs: [peer], inspect: { url in
            if url == job.destination {
                // The other job publishes after its reservation was examined.
                try Data("abc".utf8).write(to: peer.destination.appendingPathComponent("other"))
            }
            return volume
        }, control: TransferControl())) { error in
            XCTAssertTrue(error.localizedDescription.contains("空间不足"))
        }
    }
    func testSameMountChecksEverySourceButInspectsVolumeOnce() throws {
        let fs = try TestFiles(), target = try fs.directory("target")
        let selections = try (0..<32).map { i in SourceSelection(root: try fs.file("source/\(i).dat")) }
        var manifest = try ManifestBuilder().build(selections)
        let volume = testVolume(fs); manifest.volumes = [volume]
        let job = TransferJob(manifest: manifest, destination: target, destinationVolume: volume)
        var calls = 0
        try StartupPreparation.check(job: job, activeJobs: [], inspect: { _ in calls += 1; return volume }, control: TransferControl())
        XCTAssertEqual(calls, 2, "one source mount and one target volume")
        try FileManager.default.removeItem(at: selections.last!.root)
        XCTAssertThrowsError(try StartupPreparation.check(job: job, activeJobs: [], inspect: { _ in volume }, control: TransferControl()))
    }
    func testPauseDuringSlowDeviceCheckStopsBeforeCopy() async throws {
        let fs = try TestFiles(), job = try testJob(fs)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let queue = try TransferQueue(store: JobStore(directory: fs.root.appendingPathComponent("state")), inspect: { url in
            if url == job.manifest.selections[0].root { entered.signal(); _ = release.wait(timeout: .now() + 3) }
            return testVolume(fs)
        })
        try await queue.enqueue(job); try await queue.start(ids: [job.id])
        let started = await Task.detached { entered.wait(timeout: .now() + 3) == .success }.value
        XCTAssertTrue(started)
        let preparing = await queue.snapshot().jobs.first
        XCTAssertTrue(preparing?.message?.contains("正在检查") == true)
        let begin = ProcessInfo.processInfo.systemUptime
        try await queue.pause(id: job.id)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - begin, 1)
        release.signal()
        for _ in 0..<300 {
            let state = await queue.snapshot().jobs.first?.state
            if state == .paused { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let result = await queue.snapshot().jobs.first
        XCTAssertEqual(result?.state, .paused)
        XCTAssertTrue(result?.results.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.destination.appendingPathComponent("a").path))
        try await queue.closeSession()
    }
    func testCancelDuringSlowDeviceCheckStopsBeforeCopy() async throws {
        let fs = try TestFiles(), job = try testJob(fs)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let queue = try TransferQueue(store: JobStore(directory: fs.root.appendingPathComponent("state")), inspect: { url in
            if url == job.manifest.selections[0].root { entered.signal(); _ = release.wait(timeout: .now() + 3) }
            return testVolume(fs)
        })
        try await queue.enqueue(job); try await queue.start(ids: [job.id])
        let started = await Task.detached { entered.wait(timeout: .now() + 3) == .success }.value
        XCTAssertTrue(started)
        try await queue.cancel(id: job.id); release.signal()
        for _ in 0..<300 {
            if await queue.snapshot().jobs.first?.state == .cancelled { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let result = await queue.snapshot().jobs.first
        XCTAssertEqual(result?.state, .cancelled)
        XCTAssertTrue(result?.results.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.destination.appendingPathComponent("a").path))
        try await queue.closeSession()
    }
    func testMissingSourceIsRejectedBeforeDestinationWrites() async throws {
        let fs = try TestFiles(), job = try testJob(fs)
        try FileManager.default.removeItem(at: job.manifest.selections[0].root)
        let queue = try TransferQueue(store: JobStore(directory: fs.root.appendingPathComponent("state")), inspect: { _ in testVolume(fs) })
        try await queue.enqueue(job); try await queue.start(ids: [job.id])
        for _ in 0..<300 {
            let state = await queue.snapshot().jobs.first?.state
            if state == .needsAttention { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let result = await queue.snapshot().jobs.first
        XCTAssertEqual(result?.state, .needsAttention)
        XCTAssertTrue(result?.results.isEmpty == true)
        XCTAssertTrue(result?.message?.contains("无法读取来源") == true, result?.message ?? "")
        // A preparation failure happens before any target write; it must not create report files there.
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: job.destination.path))?.isEmpty == true)
        try await queue.closeSession()
    }
    func testSyntheticLargeStoreBenchmark() throws {
        guard ProcessInfo.processInfo.environment["COPYCARD_BENCHMARK"] == "1" else { throw XCTSkip("仅在手动运行性能基准时执行") }
        let fs = try TestFiles(); var base = try testJob(fs)
        base.manifest.entries = Array(repeating: base.manifest.entries[0], count: 8000)
        let jobs = (0..<16).map { _ -> TransferJob in var job = base; job.id = UUID(); return job }
        let store = JobStore(directory: fs.root.appendingPathComponent("state"))
        let begin = ProcessInfo.processInfo.systemUptime
        try store.save(jobs)
        let elapsed = ProcessInfo.processInfo.systemUptime - begin
        let size = try Data(contentsOf: store.directory.appendingPathComponent("jobs.json")).count
        print("STORE_BENCH bytes=\(size) saveSeconds=\(elapsed)")
    }
    func testSyntheticStartupBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["COPYCARD_BENCHMARK"] == "1" else { throw XCTSkip("仅在手动运行性能基准时执行") }
        let fs = try TestFiles(), target = try fs.directory("target")
        var sources: [SourceSelection] = []
        for i in 0..<632 {
            let file = try fs.file(String(format: "source/%04d.dat", i), Data("x".utf8))
            sources.append(SourceSelection(root: file))
        }
        let manifest = try ManifestBuilder().build(sources)
        let volume = try VolumeInspector().inspect(target)
        let job = TransferJob(manifest: manifest, destination: target, destinationVolume: volume)
        let lock = NSLock(); var count = 0; var inspectSeconds = 0.0
        let inspect: (URL) throws -> VolumeInfo = { url in
            let begin = ProcessInfo.processInfo.systemUptime
            defer { lock.lock(); count += 1; inspectSeconds += ProcessInfo.processInfo.systemUptime - begin; lock.unlock() }
            return try VolumeInspector().inspect(url)
        }
        let store = JobStore(directory: fs.root.appendingPathComponent("state"))
        let queue = try TransferQueue(store: store, inspect: inspect)
        let enq = ProcessInfo.processInfo.systemUptime
        try await queue.enqueue(job)
        let enqueueSeconds = ProcessInfo.processInfo.systemUptime - enq
        let preflightStart = ProcessInfo.processInfo.systemUptime
        _ = try Preflight(inspect: { _ in volume }).check(manifest: manifest, destination: target)
        let preflightSeconds = ProcessInfo.processInfo.systemUptime - preflightStart
        let start = ProcessInfo.processInfo.systemUptime
        try await queue.start(ids: [job.id])
        let first = target.appendingPathComponent("0000.dat")
        while !FileManager.default.fileExists(atPath: first.path), ProcessInfo.processInfo.systemUptime - start < 240 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let (measuredCount, measuredInspect) = lock.withLock { (count, inspectSeconds) }
        let bytes = (try? Data(contentsOf: store.directory.appendingPathComponent("jobs.json")).count) ?? 0
        print("STARTUP_BENCH first=\(elapsed) inspectCalls=\(measuredCount) inspectSeconds=\(measuredInspect) preflightSeconds=\(preflightSeconds) enqueueSeconds=\(enqueueSeconds) storeBytes=\(bytes)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertLessThanOrEqual(measuredCount, 2, "same-mount device inspection must be deduplicated")
        try await queue.pauseAllAndWait(); try await queue.closeSession()
    }
}
