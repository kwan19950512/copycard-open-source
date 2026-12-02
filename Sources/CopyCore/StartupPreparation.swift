import Foundation
import Darwin

enum StartupPreparation {
    private struct MountKey: Hashable { let device: UInt64; let fsid0: Int32; let fsid1: Int32 }
    static func check(job: TransferJob, activeJobs: [TransferJob], inspect: (URL) throws -> VolumeInfo, control: TransferControl, onStage: (String) -> Void = { _ in }) throws {
        func interrupted() throws { if control.interruption != nil { throw CancellationError() } }
        guard let anchor = job.destinationAnchor else { throw CopyProblem.invalid("旧任务缺少目录身份记录，请更换目标并重新确认") }
        onStage("正在检查来源设备…")
        try interrupted(); try anchor.validate(); onStage("正在检查目标与可用空间…")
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
        let reserved = try Preflight.reservedBytes(jobs: activeJobs, volumeID: job.destinationVolume.id, excluding: job.id, checkCancellation: interrupted)
        try interrupted(); try anchor.validate()
        let target = try inspect(job.destination)
        try interrupted()
        guard target.id == job.destinationVolume.id else { throw CopyProblem.invalid("目标设备与原任务不一致，请重新定位") }
        let preflight = try Preflight(inspect: { _ in target }).check(manifest: job.manifest, destination: job.destination,
                                                                      reservedBytes: reserved,
                                                                      resumableBytes: Preflight.resumablePartialBytes(job: job),
                                                                      checkCancellation: interrupted)
        guard preflight.canStart else { throw CopyProblem.invalid(preflight.blockers.joined(separator: "；")) }
        try interrupted(); try anchor.validate()
    }
    private static func readable(_ error: Error) -> String { FileErrorMessage.describe(error) }
}
