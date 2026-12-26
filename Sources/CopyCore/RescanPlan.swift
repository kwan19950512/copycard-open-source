import Foundation

public struct RescanPlan: Sendable {
    public let originalIDs: [UUID]
    public let originalDestination: URL
    public let manifest: CopyManifest
    public let added: [String]
    public let removed: [String]
    public let changed: [String]
    public init(job: TransferJob, scanned: CopyManifest) throws {
        let paths = SourceSnapshot.Paths(original: job.manifest, current: scanned)
        let excluded = Set((job.excludedEntries ?? []).map(paths.sourcePath))
        let oldEntries = job.manifest.entries
        let newEntries = scanned.entries.filter { excluded.isEmpty || !excluded.contains(paths.sourcePath($0)) }
        guard job.manifest.fileCount == 0 || newEntries.contains(where: { $0.kind == .file }) else {
            throw CopyProblem.invalid("重新扫描后没有原任务中的普通文件，请检查来源是否可用")
        }
        let old = Dictionary(grouping: oldEntries, by: paths.key), fresh = Dictionary(grouping: newEntries, by: paths.key)
        guard old.values.allSatisfy({ $0.count == 1 }), fresh.values.allSatisfy({ $0.count == 1 }) else { throw CopyProblem.invalid("来源路径重复，无法安全重新扫描") }
        // A case-only directory rename must not fork into two target directories when new files
        // appear under the renamed folder: new entries inherit the spelling already confirmed for
        // their parent (and for newly added parents, the spelling inherited from their parent).
        var canonicalDirectories: [String: String] = [:]
        for entry in oldEntries where entry.kind == .directory {
            canonicalDirectories[paths.key(entry)] = entry.relativePath
        }
        var revised: [ManifestEntry] = [], add: [String] = [], change: [String] = []
        for var entry in newEntries {
            if let previous = old[paths.key(entry)]?.first {
                // Keep the confirmed scope and target spelling even on a case-sensitive destination.
                entry.sourceURL = previous.sourceURL
                entry.relativePath = previous.relativePath
                if SourceSnapshot.unchanged(previous, entry) { entry.id = previous.id }
                else { change.append(entry.relativePath) }
            } else {
                if paths.collapsesCase(for: entry.sourceURL), let slash = entry.relativePath.lastIndex(of: "/") {
                    let parentRelative = String(entry.relativePath[..<slash])
                    let parentKey = paths.key(sourceURL: entry.sourceURL.deletingLastPathComponent(), relativePath: parentRelative)
                    if let canonical = canonicalDirectories[parentKey] {
                        entry.relativePath = canonical + "/" + entry.relativePath[entry.relativePath.index(after: slash)...]
                    }
                }
                if entry.kind == .directory { canonicalDirectories[paths.key(entry)] = entry.relativePath }
                add.append(entry.relativePath)
            }
            revised.append(entry)
        }
        originalIDs = oldEntries.map(\.id)
        originalDestination = job.destination.standardizedFileURL
        manifest = CopyManifest(selections: scanned.selections, entries: revised, volumes: scanned.volumes)
        added = add.sorted(); changed = change.sorted()
        removed = oldEntries.filter { fresh[paths.key($0)] == nil }.map(\.relativePath).sorted()
    }
}
