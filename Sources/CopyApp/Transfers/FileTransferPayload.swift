import AppKit
import UniformTypeIdentifiers

enum FileTransferPayload {
    static let identifier = "local.copycard.selection"
    static func provider(urls: [URL]) -> NSItemProvider {
        let provider = NSItemProvider(object: urls[0] as NSURL)
        provider.registerDataRepresentation(forTypeIdentifier: identifier, visibility: .all) { completion in
            completion(try? JSONEncoder().encode(urls), nil); return nil
        }
        return provider
    }
    static func read(_ providers: [NSItemProvider]) async -> [URL] {
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(identifier) }) {
            let data = await load(provider, type: identifier)
            return (try? JSONDecoder().decode([URL].self, from: data ?? Data()))?.filter(\.isFileURL) ?? []
        }
        var urls: [URL] = []
        for provider in providers {
            if let data = await load(provider, type: UTType.fileURL.identifier), let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { urls.append(url) }
        }
        return urls
    }
    private static func load(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
        }
    }
}
