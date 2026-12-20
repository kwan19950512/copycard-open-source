import Foundation
import Darwin

public struct ReservedTask: Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var state: JobState
    public var bytes: Int64
    public init(id: UUID, name: String, state: JobState, bytes: Int64) {
        self.id = id; self.name = name; self.state = state; self.bytes = bytes
    }
}
public struct PreflightResult: Sendable {
    public var blockers: [String]
    public var conflicts: [String]
    public var requiredBytes: Int64
    public var projectedFree: Int64?
    public var immediateFree: Int64?
    public var importantCapacity: Int64?
    public var remainingBytes: Int64 = 0
    public var reservedBytes: Int64 = 0
    public var safetyReserve: Int64 = 0
    public var checkedAt: Date = Date()
    /// Finder-consistent available space: the larger of immediate free and macOS reclaimable capacity.
    public var availableBytes: Int64?
    public var warnings: [String] = []
    /// Available space still missing for this batch. Zero when the check is not space limited.
    public var spaceShortfall: Int64 = 0
    /// Incomplete jobs whose confirmed reservation is part of `reservedBytes`.
    public var reservedTasks: [ReservedTask] = []
    public var canStart: Bool { blockers.isEmpty }
    public init(blockers: [String], conflicts: [String], requiredBytes: Int64, projectedFree: Int64?,
                immediateFree: Int64?, importantCapacity: Int64?, remainingBytes: Int64 = 0,
                reservedBytes: Int64 = 0, safetyReserve: Int64 = 0, checkedAt: Date = Date(),
                spaceShortfall: Int64 = 0, reservedTasks: [ReservedTask] = [],
                availableBytes: Int64? = nil, warnings: [String] = []) {
        self.blockers = blockers; self.conflicts = conflicts; self.requiredBytes = requiredBytes
        self.projectedFree = projectedFree; self.immediateFree = immediateFree
        self.importantCapacity = importantCapacity; self.remainingBytes = remainingBytes
        self.reservedBytes = reservedBytes; self.safetyReserve = safetyReserve
        self.checkedAt = checkedAt; self.spaceShortfall = spaceShortfall; self.reservedTasks = reservedTasks
        self.availableBytes = availableBytes; self.warnings = warnings
    }
    /// A failed check stays visible instead of leaving the preview stuck on a spinner.
    public static func failure(_ message: String) -> PreflightResult {
        PreflightResult(blockers: [message], conflicts: [], requiredBytes: 0, projectedFree: nil,
                        immediateFree: nil, importantCapacity: nil)
    }
}
public struct Preflight {
    private let inspect: (URL) throws -> VolumeInfo
    public init(inspect: @escaping (URL) throws -> VolumeInfo = VolumeInspector().inspect) { self.inspect = inspect }
    /// Bytes already present in a resumable `.copycard-<entryID>-*.partial` file for this job.
    /// A paused job only needs the remaining bytes, not another full copy of the file.
    public static func resumablePartialBytes(job: TransferJob) -> [UUID: Int64] {
        var result: [UUID: Int64] = [:]
        for entry in job.manifest.entries where entry.kind == .file {
            guard let name = job.results[entry.id]?.temporaryName,
                  name.hasPrefix(".copycard-\(entry.id.uuidString)-"), name.hasSuffix(".partial"), !name.contains("/"),
                  let currentSource = try? FileFingerprint.read(entry.sourceURL).1, currentSource == entry.fingerprint else { continue }
            let url = job.destination.appendingPathComponent(entry.relativePath).deletingLastPathComponent().appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_size > 0, info.st_size <= entry.size else { continue }
            result[entry.id] = Int64(info.st_size)
        }
        return result
    }
    public static func remainingWriteBytes(manifest: CopyManifest, destination: URL, resumableBytes: [UUID: Int64] = [:],
                                           prefixOnConflict: Bool = false, verifiedEntryIDs: Set<UUID> = [],
                                           verifiedTargetPaths: [UUID: String] = [:],
                                           checkCancellation: () throws -> Void = {}) throws -> Int64 {
        _ = try PathSafety.directoryWithoutLinks(destination)
        var total: Int64 = 0
        for entry in manifest.entries where entry.kind == .file {
            try checkCancellation()
            if prefixOnConflict {
                // A colliding file may be saved under a new prefixed name, so reserve a full write, unless
                // this job already confirmed the file and its target still exists (resume path).
                let verifiedTarget = verifiedTargetPaths[entry.id] ?? (verifiedEntryIDs.contains(entry.id) ? entry.relativePath : nil)
                if let verifiedTarget,
                   (try? FileFingerprint.read(destination.appendingPathComponent(verifiedTarget))) != nil {
                    continue
                }
                let resumed = min(max(0, resumableBytes[entry.id] ?? 0), entry.size)
                let needed = entry.size - resumed
                let (next, overflow) = total.addingReportingOverflow(max(0, needed))
                guard !overflow else { throw CopyProblem.invalid("容量超出可计算范围") }; total = next
                continue
            }
            do { _ = try FileFingerprint.read(destination.appendingPathComponent(entry.relativePath)) }
            catch let error as POSIXError where error.code == .ENOENT {
                let resumed = min(max(0, resumableBytes[entry.id] ?? 0), entry.size)
                let needed = entry.size - resumed
                let (next, overflow) = total.addingReportingOverflow(needed)
                guard !overflow, needed >= 0 else { throw CopyProblem.invalid("容量超出可计算范围") }; total = next
            }
        }
        return total // Existing objects are verified or conflicted, never overwritten.
    }
    /// User-confirmed incomplete jobs keep their claim on space; the preview can list them and
    /// the user may explicitly cancel those jobs to release the reservation.
    public static func reservedBreakdown(jobs: [TransferJob], volumeID: String, excluding: UUID? = nil,
                                         checkCancellation: () throws -> Void = {}) throws -> (bytes: Int64, tasks: [ReservedTask]) {
        var total: Int64 = 0
        var tasks: [ReservedTask] = []
        for job in jobs where job.id != excluding && job.destinationVolume.id == volumeID
            && [.pending,.queued,.running,.paused,.needsAttention].contains(job.state) {
            let bytes = try remainingWriteBytes(manifest: job.manifest, destination: job.destination,
                                                resumableBytes: resumablePartialBytes(job: job),
                                                prefixOnConflict: job.effectiveCollisionPolicy == .prefix,
                                                verifiedEntryIDs: job.confirmedVerifiedEntryIDs,
                                                verifiedTargetPaths: job.verifiedTargetPaths,
                                                checkCancellation: checkCancellation)
            if bytes > 0 { tasks.append(ReservedTask(id: job.id, name: job.displayName, state: job.state, bytes: bytes)) }
            let (next, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { throw CopyProblem.invalid("排队容量超出可计算范围") }; total = next
        }
        return (total, tasks)
    }
    public static func reservedBytes(jobs: [TransferJob], volumeID: String, excluding: UUID? = nil, checkCancellation: () throws -> Void = {}) throws -> Int64 {
        try reservedBreakdown(jobs: jobs, volumeID: volumeID, excluding: excluding, checkCancellation: checkCancellation).bytes
    }
    public func check(manifest: CopyManifest, destination: URL, reservedBytes: Int64 = 0, resumableBytes: [UUID: Int64] = [:],
                      reservedTasks: [ReservedTask] = [], prefixOnConflict: Bool = false,
                      verifiedEntryIDs: Set<UUID> = [], verifiedTargetPaths: [UUID: String] = [:],
                      checkCancellation: () throws -> Void = {}) throws -> PreflightResult {
        let volume = try inspect(destination)
        var blockers: [String] = []; var conflicts: [String] = []
        do { _ = try PathSafety.directoryWithoutLinks(destination) }
        catch { blockers.append(error.localizedDescription) }
        if volume.readOnly { blockers.append("目标磁盘只读") }
        if reservedBytes < 0 { blockers.append("队列空间预留无效") }
        for source in manifest.selections {
            try checkCancellation()
            if PathSafety.contains(source.root, destination) { blockers.append("目标不能位于来源内部：\(source.root.lastPathComponent)") }
        }
        let existing = try PathSafety.existingAncestor(destination)
        if !FileManager.default.isWritableFile(atPath: existing.path) { blockers.append("没有目标目录写入权限") }
        var names = Set<String>()
        for entry in manifest.entries {
            try checkCancellation()
            do { try PathSafety.validateRelative(entry.relativePath) }
            catch { blockers.append("无效路径：\(entry.relativePath)"); continue }
            var key = entry.relativePath.precomposedStringWithCanonicalMapping
            if !volume.caseSensitive { key = key.lowercased() }
            if !names.insert(key).inserted, !prefixOnConflict {
                blockers.append("所选文件的目标路径重名：\(entry.relativePath)；选择「同名文件：加来源前缀另存」可以并排保存")
            }
            if entry.kind == .unsupported { blockers.append("无法复制并校验：\(entry.relativePath)。\(entry.unsupportedReason ?? "此对象不是受支持的普通文件或目录")。可在预览中明确排除此项后继续其他文件。") }
            if let maxSize = volume.maximumFileSize, entry.size > maxSize { blockers.append("超出目标文件系统单文件大小限制：\(entry.relativePath)") }
            let target = destination.appendingPathComponent(entry.relativePath)
            if PathSafety.contains(entry.sourceURL, target) { blockers.append("目标会覆盖来源：\(entry.relativePath)") }
            var current = destination
            for part in entry.relativePath.split(separator: "/") {
                current.appendPathComponent(String(part))
                if let info = try? FileFingerprint.read(current), info.0 == .unsupported {
                    blockers.append("目标含链接或特殊文件：\(entry.relativePath)"); break
                }
            }
            if let info = try? FileFingerprint.read(target), !(entry.kind == .directory && info.0 == .directory) {
                conflicts.append(entry.relativePath)
            }
        }
        let remaining: Int64
        try checkCancellation()
        do { remaining = try Self.remainingWriteBytes(manifest: manifest, destination: destination, resumableBytes: resumableBytes,
                                                     prefixOnConflict: prefixOnConflict, verifiedEntryIDs: verifiedEntryIDs,
                                                     verifiedTargetPaths: verifiedTargetPaths,
                                                     checkCancellation: checkCancellation) }
        catch { try checkCancellation(); remaining = manifest.totalBytes; blockers.append("无法检查目标现有文件，不能确定剩余写入量：\(error.localizedDescription)") }
        let reserve = max(Int64(67_108_864), remaining / 100)
        let (base, overflow1) = remaining.addingReportingOverflow(max(0, reservedBytes))
        let (required, overflow2) = base.addingReportingOverflow(reserve)
        if overflow1 || overflow2 { blockers.append("所需容量超出可计算范围") }
        var spaceShortfall: Int64 = 0
        var warnings: [String] = []
        // Finder treats reclaimable capacity (for example purgeable APFS snapshots) as available.
        // Match that number for admission, and warn that macOS may need to reclaim space while writing.
        let available = [volume.immediateFree, volume.importantCapacity].compactMap { $0 }.max()
        if let available {
            if available < required {
                spaceShortfall = required - available
                var message = "可用空间不足：还差 \(bytesText(spaceShortfall))（含其他任务预留和安全余量）。即时可用 \(volume.immediateFree.map(bytesText) ?? "未知")，系统可回收后约 \(volume.importantCapacity.map(bytesText) ?? "未知")。请释放目标盘空间后点「重新检查空间」。"
                if volume.root.path != "/" {
                    message += " 目标在外接盘时，请清空该盘自己的废纸篓。"
                }
                blockers.append(message)
            } else {
                if let important = volume.importantCapacity, let immediate = volume.immediateFree,
                   important > immediate, required > immediate {
                    warnings.append("即时可用 \(bytesText(immediate))，另有约 \(bytesText(important - immediate)) 由系统按需回收；若回收不及时会自动暂停并保留进度。")
                }
            }
        } else { blockers.append("无法确定可用容量，请重新连接目标") }
        return PreflightResult(blockers: blockers, conflicts: conflicts, requiredBytes: required,
                               projectedFree: overflow1 || overflow2 ? nil : available.map { $0 - required },
                               immediateFree: volume.immediateFree, importantCapacity: volume.importantCapacity,
                               remainingBytes: remaining, reservedBytes: max(0, reservedBytes), safetyReserve: reserve,
                               spaceShortfall: spaceShortfall, reservedTasks: reservedTasks,
                               availableBytes: available, warnings: warnings)
    }
}

private func bytesText(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}
