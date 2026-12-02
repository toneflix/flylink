import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo or video picked from the library, copied out as a file. Taken in the most compatible format,
/// so computers without HEIC support can still open it.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedMedia(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedMedia(copying: $0.file) }
    }

    init(copying file: URL) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        url = folder.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }

    static func load(_ items: [PhotosPickerItem]) async -> [URL] {
        var urls: [URL] = []

        for item in items {
            if let media = try? await item.loadTransferable(type: PickedMedia.self) { urls.append(media.url) }
        }

        return urls
    }
}

/// The photo library and Files pickers behind "Send photos" and "Send files". `onPick` gets the files and whether
/// they are the app's own copies, which can be moved instead of copied.
struct SendPickers: ViewModifier {
    @Binding var photos: Bool
    @Binding var files: Bool
    let onPick: ([URL], Bool) -> Void

    @State private var items: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $photos, selection: $items, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
            .onChange(of: items) { _, picked in
                guard !picked.isEmpty else { return }

                Task {
                    let urls = await PickedMedia.load(picked)
                    items = []
                    if !urls.isEmpty { onPick(urls, true) }
                }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result, !urls.isEmpty { onPick(urls, false) }
            }
    }
}

extension View {
    func sendPickers(photos: Binding<Bool>, files: Binding<Bool>, onPick: @escaping ([URL], Bool) -> Void) -> some View {
        modifier(SendPickers(photos: photos, files: files, onPick: onPick))
    }
}
