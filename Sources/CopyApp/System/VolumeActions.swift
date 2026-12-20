import AppKit
import CopyCore

enum VolumeActions {
    static func eject(_ url: URL, jobs: [TransferJob]) async throws {
        let volume = try await Task.detached { try VolumeInspector().inspect(url) }.value
        guard !jobs.contains(where: { [.running, .queued, .paused, .needsAttention].contains($0.state) && ($0.destinationVolume.id == volume.id || $0.manifest.volumes.contains { $0.id == volume.id }) }) else {
            throw CopyProblem.invalid("这个设备仍有未完成的任务，请先完成或取消相关任务再推出")
        }
        try await Task.detached { try NSWorkspace.shared.unmountAndEjectDevice(at: url) }.value
    }
}
