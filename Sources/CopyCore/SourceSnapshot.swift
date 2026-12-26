import Foundation

enum SourceSnapshot {
    struct Paths {
        private let roots: [(path: String, resolved: String, caseSensitive: Bool)]

        init(original: CopyManifest, current: CopyManifest) {
            // A more specific mount takes precedence over its parent (including "/").
            roots = (original.volumes + current.volumes)
                .map {
                    let raw = $0.root.standardizedFileURL.path
                    return (path: raw, resolved: URL(fileURLWithPath: raw).resolvingSymlinksInPath().path, caseSensitive: $0.caseSensitive)
                }
                .sorted { $0.path.count > $1.path.count }
        }

        private func ignoresCase(_ path: String) -> Bool {
            if let volume = roots.first(where: { $0.path == "/" || path == $0.path || path.hasPrefix($0.path + "/") }) {
                return volume.caseSensitive == false
            }
            // A source URL may have been resolved through a symlink (for example /private/var vs /var)
            // while the volume root was recorded unresolved. Only pay for resolution when raw prefixes miss.
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if let volume = roots.first(where: { $0.resolved == "/" || resolved == $0.resolved || resolved.hasPrefix($0.resolved + "/") }) {
                return volume.caseSensitive == false
            }
            return false
        }

        /// Use one spelling for the volume part of a path. In production /Volumes roots are already
        /// canonical; this only resolves when the root is reached through a symlink (e.g. /var vs /private/var).
        private func comparablePath(_ path: String) -> String {
            if let volume = roots.first(where: { $0.path == "/" || path == $0.path || path.hasPrefix($0.path + "/") }) {
                return volume.path == volume.resolved ? path : URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if roots.contains(where: { $0.resolved == "/" || resolved == $0.resolved || resolved.hasPrefix($0.resolved + "/") }) {
                return resolved
            }
            return path
        }

        func sourcePath(_ entry: ManifestEntry) -> String {
            let path = comparablePath(entry.sourceURL.standardizedFileURL.path)
            return ignoresCase(path) ? path.lowercased() : path
        }

        func collapsesCase(for url: URL) -> Bool {
            ignoresCase(url.standardizedFileURL.path)
        }

        func key(sourceURL: URL, relativePath: String) -> String {
            let path = comparablePath(sourceURL.standardizedFileURL.path)
            let key = path + "\0" + relativePath
            return ignoresCase(path) ? key.lowercased() : key
        }

        func key(_ entry: ManifestEntry) -> String {
            key(sourceURL: entry.sourceURL, relativePath: entry.relativePath)
        }
    }

    static func unchanged(_ before: ManifestEntry, _ after: ManifestEntry) -> Bool {
        guard before.kind == after.kind else { return false }
        switch before.kind {
        case .directory: return true // Children are compared separately.
        case .file where before.size == 0 && after.size == 0: return true
        default: return before.fingerprint == after.fingerprint
        }
    }

    struct Diff {
        var added: [String]
        var removed: [String]
        var changed: [String]
        var volumesChanged: Bool
        var blocksCompletion: Bool { volumesChanged || !removed.isEmpty || !changed.isEmpty }
        var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && !volumesChanged }
    }

    static func diff(original: CopyManifest, current: CopyManifest, excluded: [ManifestEntry]) -> Diff {
        let paths = Paths(original: original, current: current)
        let excludedPaths = Set(excluded.map(paths.sourcePath))
        func relevant(_ manifest: CopyManifest) -> [String: ManifestEntry]? {
            var entries: [String: ManifestEntry] = [:]
            for entry in manifest.entries where excludedPaths.isEmpty || !excludedPaths.contains(paths.sourcePath(entry)) {
                let key = paths.key(entry)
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
            if !unchanged(entry, now) { changed.append(entry.relativePath) }
        }
        for (key, entry) in after where before[key] == nil { added.append(entry.relativePath) }
        return Diff(added: added.sorted(), removed: removed.sorted(), changed: changed.sorted(), volumesChanged: volumesChanged)
    }

    static func hasChanges(original: CopyManifest, current: CopyManifest, excluded: [ManifestEntry]) -> Bool {
        !diff(original: original, current: current, excluded: excluded).isEmpty
    }
}
