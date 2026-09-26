import Foundation
import CopyCore

struct TransferActions {
    func prepare(sources: [URL], destination: URL, algorithm: HashAlgorithm = .xxh64) async throws -> TransferJob {
        try await Task.detached {
            let target = destination.standardizedFileURL.resolvingSymlinksInPath()
            if sources.contains(where: { $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == target }) {
                throw CopyProblem.invalid("不能粘贴回原位置，请打开另一个目标文件夹。")
            }
            let manifest = try ManifestBuilder().build(sources.map { SourceSelection(root: $0) })
            return TransferJob(manifest: manifest, destination: destination,
                               destinationVolume: try VolumeInspector().inspect(destination), algorithm: algorithm)
        }.value
    }
    func retarget(job: TransferJob, destination: URL) async throws -> TransferJob {
        try await Task.detached {
            var updated = job
            updated.destination = destination; updated.destinationVolume = try VolumeInspector().inspect(destination)
            updated.destinationAnchor = try DestinationAnchor.capture(destination)
            updated.state = .pending; updated.results = [:]; updated.message = nil
            updated.reportStatus = .pending; updated.reportPaths = []; updated.reportMessage = nil
            return updated
        }.value
    }
}
