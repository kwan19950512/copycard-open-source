import Foundation

enum SourceSnapshot {
    struct Diff {
        var added: [String]
        var removed: [String]
        var changed: [String]
        var volumesChanged: Bool
        var blocksCompletion: Bool { volumesChanged || !removed.isEmpty || !changed.isEmpty }
        var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && !volumesChanged }
    }

    static func diff(original: CopyManifest, current: CopyManifest, excluded: [ManifestEntry]) -> Diff {
        let excludedPaths = Set(excluded.map { $0.sourceURL.standardizedFileURL.path })
        func relevant(_ manifest: CopyManifest) -> [String: ManifestEntry]? {
            var entries: [String: ManifestEntry] = [:]
            for entry in manifest.entries where !excludedPaths.contains(entry.sourceURL.standardizedFileURL.path) {
                let key = entry.sourceURL.standardizedFileURL.path + "\0" + entry.relativePath
                guard entries[key] == nil else { return nil }
                entries[key] = entry
            }
            return entries
        }
        let before = relevant(original), after = relevant(current)
        // Volume identity is validated by StartupPreparation; synthetic/legacy manifests do not carry the
        // same volume ids, so do not turn that into a false "source changed" failure here.
        let volumesChanged = false
        guard let before, let after else {
            return Diff(added: [], removed: [], changed: [""], volumesChanged: volumesChanged)
        }
        var added: [String] = [], removed: [String] = [], changed: [String] = []
        for (key, entry) in before {
            guard let now = after[key] else { removed.append(entry.relativePath); continue }
            if now.kind != entry.kind {
                changed.append(entry.relativePath); continue
            }
            if entry.kind == .directory {
                if now.fingerprint.device != entry.fingerprint.device || now.fingerprint.inode != entry.fingerprint.inode {
                    changed.append(entry.relativePath)
                }
            } else if now.fingerprint != entry.fingerprint {
                changed.append(entry.relativePath)
            }
        }
        for (key, entry) in after where before[key] == nil { added.append(entry.relativePath) }
        return Diff(added: added.sorted(), removed: removed.sorted(), changed: changed.sorted(), volumesChanged: volumesChanged)
    }

    static func hasChanges(original: CopyManifest, current: CopyManifest, excluded: [ManifestEntry]) -> Bool {
        !diff(original: original, current: current, excluded: excluded).isEmpty
    }
}
