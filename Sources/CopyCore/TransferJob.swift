import Foundation

public enum JobState: String, Codable, Sendable { case pending, queued, running, paused, cancelled, needsAttention, completed }
public enum ReportState: String, Codable, Sendable { case pending, saved, failed }
public struct TransferJob: Codable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var batchID: UUID?
    public var manifest: CopyManifest
    public var destination: URL
    public var destinationVolume: VolumeInfo
    public var destinationAnchor: DestinationAnchor?
    public var algorithm: HashAlgorithm
    public var state: JobState = .pending
    public var results: [UUID: FileCopyResult] = [:]
    public var message: String?
    public var createdAt: Date = Date()
    public var reportStatus: ReportState = .pending
    public var reportPaths: [URL] = []
    public var reportMessage: String?
    public var successfulFiles: Int { manifest.entries.filter { $0.kind == .file && results[$0.id]?.status.verified == true }.count }
    public var problemCount: Int { results.values.filter { !$0.status.verified }.count }
    public init(manifest: CopyManifest, destination: URL, destinationVolume: VolumeInfo, algorithm: HashAlgorithm = .xxh64) {
        self.manifest = manifest; self.destination = destination; self.destinationVolume = destinationVolume; self.algorithm = algorithm
        destinationAnchor = try? DestinationAnchor.capture(destination)
    }
}
public struct QueueSnapshot: Sendable {
    public var jobs: [TransferJob]
    public var progress: [UUID: CopyProgress]
    public var persistenceError: String?
    public init(jobs: [TransferJob], progress: [UUID: CopyProgress], persistenceError: String?) {
        self.jobs = jobs; self.progress = progress; self.persistenceError = persistenceError
    }
}
