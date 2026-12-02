import FlyyLinkKit
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Puts what was copied on a computer, text, pictures or files, on the iPhone's clipboard, and sends what the user
/// pastes into the app to every paired computer. iOS only lets the app read the clipboard when the user pastes, so
/// sending is always a tap. Mirrors ClipboardPlugin.kt.
final class ClipboardPlugin: PhonePlugin {
    let incoming: Set<String> = [PacketType.clipboard, PacketType.clipboardConnect, PacketType.clipboardFile]
    let outgoing: Set<String> = [PacketType.clipboard, PacketType.clipboardConnect, PacketType.clipboardFile]
    let features: Set<PhoneFeature> = [.clipboard]

    /// Paired computers seen so far, by id. Guarded by `lock`.
    private var devices: [String: WeakDevice] = [:]
    private let lock = NSLock()
    private let files = FileManager.default
    private let transfers = DispatchQueue(label: "clipboard.transfers", qos: .userInitiated)

    /// The clipboard's change count right after a computer filled it, so that copy isn't offered back.
    private(set) var receivedChange: Int?

    func onPaired(_ device: Device) {
        guard Self.accepts(device) else { return }

        lock.withLock { devices[device.id] = WeakDevice(device) }
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        if let file = Clipboard.file(packet) {
            transfers.async { self.receive(file, packet: packet, from: device) }
            return
        }

        guard let content = Clipboard.content(packet) else { return }

        DispatchQueue.main.async {
            UIPasteboard.general.string = content
            self.receivedChange = UIPasteboard.general.changeCount
        }
    }

    /// Paired computers that take clipboard text right now.
    var computers: [Device] {
        lock.withLock { devices.values.compactMap(\.device) }.filter { $0.isPaired && Self.accepts($0) }
    }

    /// Sends what the user pasted and returns how many computers it went to.
    @MainActor
    func send(_ providers: [NSItemProvider]) async -> Int {
        let targets = computers
        guard !targets.isEmpty, let provider = providers.first else { return 0 }

        if let text = await Self.text(from: provider) {
            let packet = Clipboard.packet(text)
            return targets.filter { $0.send(packet) }.count
        }

        guard let file = await Self.file(from: provider) else { return 0 }

        transfers.async { self.send(file, to: targets) }
        return targets.count
    }

    private func send(_ file: CopiedFile, to targets: [Device]) {
        let packet = Clipboard.filePacket(name: file.url.lastPathComponent, mimeType: file.mimeType)
        let group = DispatchGroup()

        for device in targets {
            guard let source = try? FileHandle(forReadingFrom: file.url) else { continue }

            let done = Once {
                try? source.close()
                group.leave()
            }

            group.enter()
            if !device.sendWithPayload(packet, size: file.size, source: source, completion: { _ in done.run() }) {
                done.run()
            }
        }

        group.notify(queue: transfers) { [files] in
            try? files.removeItem(at: file.url.deletingLastPathComponent())
        }
    }

    /// Saves the copied picture or file, then puts it on the clipboard so any app can paste it.
    private func receive(_ file: ClipboardFile, packet: NetworkPacket, from device: Device) {
        let folder = files.temporaryDirectory.appendingPathComponent("Clipboard", isDirectory: true)
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(file.safeName)

        try? files.removeItem(at: folder)
        guard (try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              files.createFile(atPath: target.path, contents: nil),
              let sink = try? FileHandle(forWritingTo: target),
              let download = try? device.receivePayload(packet, into: sink)
        else { return }

        download.whenComplete { result in
            try? sink.close()
            guard case .success = result else { return }

            DispatchQueue.main.async {
                Self.paste(target, mimeType: file.mimeType)
                self.receivedChange = UIPasteboard.general.changeCount
            }
        }
    }

    /// Copies the data onto the clipboard, so it still pastes after the file is gone.
    private static func paste(_ url: URL, mimeType: String) {
        guard let data = try? Data(contentsOf: url) else { return }

        let type = UTType(mimeType: mimeType) ?? UTType(filenameExtension: url.pathExtension) ?? .data
        UIPasteboard.general.setItems([[type.identifier: data]])
    }

    private static func accepts(_ device: Device) -> Bool {
        let identity = device.link.identity

        return identity.deviceType.isComputer && identity.incomingCapabilities.contains(PacketType.clipboard)
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: String.self) {
            let text = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) }
            }
            if let text, !text.isEmpty { return text }
        }

        if provider.canLoadObject(ofClass: URL.self) {
            return await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url?.absoluteString) }
            }
        }

        return nil
    }

    /// Copies a pasted picture or file into the app, if it is small enough to send.
    private static func file(from provider: NSItemProvider) async -> CopiedFile? {
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) })
            ?? provider.registeredContentTypes.first(where: { $0.conforms(to: .data) })
        else { return nil }

        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                done.resume(returning: url.flatMap { CopiedFile(copying: $0, type: type, suggestedName: provider.suggestedName) })
            }
        }
    }
}

/// A pasted picture or file, copied out of the system's temporary location.
private struct CopiedFile {
    let url: URL
    let mimeType: String
    let size: Int64

    init?(copying source: URL, type: UTType, suggestedName: String?) {
        let files = FileManager.default
        let size = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        guard size > 0, size <= Clipboard.fileLimit else { return nil }

        let fallback = suggestedName.map { name in
            type.preferredFilenameExtension.map { name.hasSuffix(".\($0)") ? name : "\(name).\($0)" } ?? name
        }
        let name = Share.safeName(fallback ?? source.lastPathComponent)
        let target = files.temporaryDirectory
            .appendingPathComponent("Copied", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name)

        guard (try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              (try? files.copyItem(at: source, to: target)) != nil
        else { return nil }

        url = target
        mimeType = type.preferredMIMEType ?? "application/octet-stream"
        self.size = size
    }
}

/// Holds a device without keeping it alive after it disconnects.
private struct WeakDevice {
    weak var device: Device?

    init(_ device: Device) {
        self.device = device
    }
}

/// Runs its work the first time it is asked, however often that is.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var work: (() -> Void)?

    init(_ work: @escaping () -> Void) {
        self.work = work
    }

    func run() {
        let pending = lock.withLock { () -> (() -> Void)? in
            defer { work = nil }
            return work
        }
        pending?()
    }
}
