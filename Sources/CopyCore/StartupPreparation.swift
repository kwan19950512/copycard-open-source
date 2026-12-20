import Foundation
import Darwin

enum StartupPreparation {
    private struct MountKey: Hashable { let device: UInt64; let fsid0: Int32; let fsid1: Int32 }

    /// Validates the destination anchor, every source mount and the target device identity.
    /// Used by both a normal copy start and a verify-only pass; the latter needs no free-space reservation.
    /// Source mounts and destination anchor only; the expensive target inspection is separate so the
    /// reservation snapshot is taken before another job can publish new files to the target.
    private static func validateSourceIdentity(job: TransferJob, inspect: (URL) throws -> VolumeInfo,
                                               control: TransferControl, onStage: (String) -> Void) throws {
        func interrupted() throws { if control.interruption != nil { throw CancellationError() } }
        guard let anchor = job.destinationAnchor else { throw CopyProblem.invalid("旧任务缺少目录身份记录，请更换目标并重新确认") }
        onStage("正在检查来源设备…")
        try interrupted(); try anchor.validate()
        var checked = Set<MountKey>()
        for selection in job.manifest.selections {
            try interrupted()
            let name = selection.root.lastPathComponent
            let fingerprint: FileFingerprint
            do { fingerprint = try FileFingerprint.read(selection.root).1 }
            catch { throw CopyProblem.invalid("无法读取来源「\(name)」：\(Self.readable(error))") }
            var volume = statfs()
            guard statfs(selection.root.path, &volume) == 0 else {
                throw CopyProblem.invalid("无法检查来源设备「\(name)」：磁盘未连接或已推出")
            }
            let key = MountKey(device: fingerprint.device, fsid0: volume.f_fsid.val.0, fsid1: volume.f_fsid.val.1)
            if checked.insert(key).inserted {
                let current: VolumeInfo
                do { current = try inspect(selection.root) }
                catch { throw CopyProblem.invalid("无法检查来源「\(name)」：\(Self.readable(error))") }
                try interrupted()
                guard job.manifest.volumes.contains(where: { $0.id == current.id }), !current.id.hasPrefix("unverified-") else {
                    throw CopyProblem.invalid("来源设备身份无法确认，请重新选择")
                }
            }
        }
        try interrupted(); try anchor.validate()
    }

    private static func validateTargetIdentity(job: TransferJob, inspect: (URL) throws -> VolumeInfo,
                                               control: TransferControl, onStage: (String) -> Void) throws -> VolumeInfo {
        func interrupted() throws { if control.interruption != nil { throw CancellationError() } }
        onStage("正在检查目标设备…")
        let target = try inspect(job.destination)
        try interrupted()
        guard target.id == job.destinationVolume.id else { throw CopyProblem.invalid("目标设备与原任务不一致，请重新定位") }
        try interrupted(); try job.destinationAnchor?.validate()
        return target
    }

    /// Full identity check used by a verify-only pass; no free-space reservation is needed.
    static func validateIdentity(job: TransferJob, inspect: (URL) throws -> VolumeInfo,
                                 control: TransferControl, onStage: (String) -> Void = { _ in }) throws {
        try validateSourceIdentity(job: job, inspect: inspect, control: control, onStage: onStage)
        _ = try validateTargetIdentity(job: job, inspect: inspect, control: control, onStage: onStage)
    }

    static func check(job: TransferJob, activeJobs: [TransferJob], inspect: (URL) throws -> VolumeInfo,
                      control: TransferControl, onStage: (String) -> Void = { _ in }) throws {
        func interrupted() throws { if control.interruption != nil { throw CancellationError() } }
        try validateSourceIdentity(job: job, inspect: inspect, control: control, onStage: onStage)
        let reserved = try Preflight.reservedBytes(jobs: activeJobs, volumeID: job.destinationVolume.id, excluding: job.id, checkCancellation: interrupted)
        let target = try validateTargetIdentity(job: job, inspect: inspect, control: control, onStage: onStage)
        try interrupted(); try job.destinationAnchor?.validate()
        let preflight = try Preflight(inspect: { _ in target }).check(manifest: job.manifest, destination: job.destination,
                                                                      reservedBytes: reserved,
                                                                      resumableBytes: Preflight.resumablePartialBytes(job: job),
                                                                      prefixOnConflict: job.effectiveCollisionPolicy == .prefix,
                                                                      verifiedEntryIDs: job.confirmedVerifiedEntryIDs,
                                                                      verifiedTargetPaths: job.verifiedTargetPaths,
                                                                      checkCancellation: interrupted)
        guard preflight.canStart else { throw CopyProblem.invalid(preflight.blockers.joined(separator: "；")) }
        try interrupted(); try job.destinationAnchor?.validate()
    }

    private static func readable(_ error: Error) -> String { FileErrorMessage.describe(error) }
}
