import Foundation
import UniformTypeIdentifiers

/// What was shared, turned into files in the extension's own folder and a link or text.
struct SharedItems {
    var files: [URL] = []
    var text: String?

    var isEmpty: Bool { files.isEmpty && text == nil }

    /// Deletes the copies made while loading, each in its own folder.
    func removeCopies() {
        files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
    }

    /// "3 photos", "report.pdf", or the link's site.
    var summary: String {
        if files.count == 1 { return files[0].lastPathComponent }
        if !files.isEmpty {
            let images = files.allSatisfy { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
            return "\(files.count) \(images ? "photos" : "files")"
        }

        guard let shared = text.flatMap(SharedText.init) else { return "" }
        return shared.link?.host ?? shared.preview
    }

    /// Reads every attachment. Files are copied, because iOS deletes the originals once each load returns.
    static func load(_ providers: [NSItemProvider]) async -> SharedItems {
        var items = SharedItems()
        var texts: [String] = []
        var links: [String] = []

        for provider in providers {
            switch await Item.load(provider) {
            case .file(let url): items.files.append(url)
            case .link(let link): links.append(link)
            case .text(let text): texts.append(text)
            case nil: break
            }
        }

        // Safari shares a page as its link and its title; the link is what matters.
        items.text = links.first ?? (texts.isEmpty ? nil : texts.joined(separator: "\n"))
        return items
    }

    private enum Item {
        case file(URL)
        case link(String)
        case text(String)

        static func load(_ provider: NSItemProvider) async -> Item? {
            if let type = concrete([.movie, .image], in: provider) {
                return await file(provider, type: type)
            }
            // A named document, such as a .txt from Files, goes as a file rather than as its text.
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || isNamedDocument(provider) {
                return await file(provider, type: provider.registeredTypeIdentifiers.first ?? UTType.item.identifier)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await object(URL.self, from: provider) {
                return .link(url.absoluteString)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await object(String.self, from: provider) {
                return .text(text)
            }
            if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .data) == true }) {
                return await file(provider, type: type)
            }

            return nil
        }

        /// The provider's own type identifier for the first of `types` it has, which loads more reliably than the abstract one.
        private static func concrete(_ types: [UTType], in provider: NSItemProvider) -> String? {
            for type in types {
                if let id = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: type) == true }) { return id }
            }

            return nil
        }

        private static func isNamedDocument(_ provider: NSItemProvider) -> Bool {
            guard let name = provider.suggestedName, !(name as NSString).pathExtension.isEmpty else { return false }

            return !provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }

        private static func file(_ provider: NSItemProvider, type: String) async -> Item? {
            await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    continuation.resume(returning: url.flatMap { copy($0, suggested: provider.suggestedName) }.map { Item.file($0) })
                }
            }
        }

        private static func object<T: _ObjectiveCBridgeable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
            where T._ObjectiveCType: NSItemProviderReading {
            await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
            }
        }

        /// Copies a loaded file into its own folder, named as the sharing app suggested when it did.
        private static func copy(_ source: URL, suggested: String?) -> URL? {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            var name = source.lastPathComponent
            if let suggested, !suggested.isEmpty {
                name = (suggested as NSString).pathExtension.isEmpty && !source.pathExtension.isEmpty
                    ? "\(suggested).\(source.pathExtension)"
                    : suggested
            }

            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
                try FileManager.default.copyItem(at: source, to: target)
                return target
            } catch {
                return nil
            }
        }
    }
}
