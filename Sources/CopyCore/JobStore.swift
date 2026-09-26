import Foundation

public struct JobStore {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    private struct Envelope: Codable { var version = 1; var jobs: [TransferJob] }
    public func load() throws -> [TransferJob] {
        let url = directory.appendingPathComponent("jobs.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
        guard envelope.version == 1 else { throw CopyProblem.invalid("任务记录版本不受支持，原记录已保留") }
        guard Set(envelope.jobs.map(\.id)).count == envelope.jobs.count else { throw CopyProblem.invalid("任务记录损坏：重复标识") }
        return envelope.jobs.map { job in
            var restored = job
            if [.running, .queued].contains(job.state) { restored.state = .paused; restored.message = "等待手动继续" }
            return restored
        }
    }
    public func save(_ jobs: [TransferJob]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(Envelope(jobs: jobs))
        try bytes.write(to: directory.appendingPathComponent("jobs.json"), options: .atomic)
    }
}
