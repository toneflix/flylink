import FlyyLinkKit
import UIKit

/// Moves files, links and text between the iPhone and other devices, and the files of an accepted FlyyDrop.
/// Files land in the app's folder in Files, links show in Recent to open, and text lands on the clipboard.
/// A file that stops halfway resumes when the other device reconnects, even after iOS ends the app.
final class SharePlugin: PhonePlugin {
    let incoming: Set<String> = [PacketType.shareRequest, PacketType.shareResume]
    let outgoing: Set<String> = [PacketType.shareRequest, PacketType.shareResume]

    /// Called with each new or updated Recent entry, on any thread.
    var onActivity: ((Activity) -> Void)?

    /// A file arrived, or a link to open.
    var onReceived: ((Activity) -> Void)?

    /// Where received files are saved: the app's folder in Files.
    let folder: URL

    /// Copies of the files being sent, kept until they are through so a stopped transfer can resume.
    let outbox: URL

    private let store: TransferStore
    private let files = FileManager.default
    private let lock = NSLock()

    /// The Recent entry of each unfinished transfer, so a resume updates the same line.
    private var activities: [String: Activity] = [:]

    init(folder: URL = SharePlugin.received, outbox: URL = SharePlugin.defaultOutbox, store: TransferStore = TransferStore()) {
        self.folder = folder
        self.outbox = outbox
        self.store = store
        try? files.createDirectory(at: outbox, withIntermediateDirectories: true)
    }

    static var received: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static var defaultOutbox: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
    }

    /// True while a file is moving, so the app asks iOS for time to finish it.
    var isBusy: Bool { lock.withLock { activities.values.contains(where: \.isInProgress) } }

    /// Lists the transfers left unfinished last time, and deletes the ones that waited too long.
    func restore() {
        for partial in store.removeExpired() {
            try? files.removeItem(atPath: partial.path)
        }
        removeStaleOutbox()

        for (id, file) in store.partial {
            report(id, Activity(.failed, title: (file.path as NSString).lastPathComponent, detail: "Paused · resumes when \(file.deviceName) reconnects"))
        }
        for (id, file) in store.offered {
            report(id, Activity(.failed, title: (file.path as NSString).lastPathComponent, detail: "Stopped · resumes when \(file.deviceName) reconnects"))
        }
    }

    func onPaired(_ device: Device) {
        for (id, file) in store.partial where file.deviceId == device.id {
            let have = (try? files.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            device.send(Share.resumePacket(transferId: id, offset: have))
        }
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        if let request = Share.resumeRequest(packet) {
            resume(request.transferId, from: request.offset, to: device)
            return
        }

        guard let share = Share(packet: packet) else { return }

        switch share {
        case let .file(name, size, transferId, offset): receive(packet, name: name, size: size, transferId: transferId, offset: offset, from: device)
        case .link(let link): open(link, from: device)
        case .text(let text): paste(text, from: device)
        }
    }

    // MARK: Sending

    /// Sends a link, or plain text when it isn't one.
    func send(text: String, to device: Device) {
        guard let shared = SharedText(text), device.send(shared.packet) else { return }

        if let url = shared.link {
            onActivity?(Activity(.link(url), title: url.host ?? shared.text, detail: "Opened on \(device.name)"))
        } else {
            onActivity?(Activity(.text, title: "“\(shared.preview)”", detail: "Copied to \(device.name)"))
        }
    }

    /// Offers a file in the outbox. Call off the main thread. With `flyyDropId` the file belongs to an accepted
    /// FlyyDrop, which can't be resumed; `onBytes` and `onDone` then report how it goes.
    func send(
        _ url: URL,
        to device: Device,
        flyyDropId: String? = nil,
        onBytes: ((Int64) -> Void)? = nil,
        onDone: ((Error?) -> Void)? = nil
    ) {
        let id = UUID().uuidString
        let activity = report(id, Activity(.sending, title: url.lastPathComponent, detail: "Sending to \(device.name)"))

        if flyyDropId == nil {
            _ = store.removeExpired()
            store.setOffered(id, .init(path: url.path, deviceId: device.id, deviceName: device.name, expires: Date().addingTimeInterval(TransferStore.keep)))
        }

        offer(url, id: id, flyyDropId: flyyDropId, from: 0, to: device, activity: activity, onBytes: onBytes, onDone: onDone)
    }

    /// Puts a picked file in the outbox, under its own folder so names never clash. A file the app made itself
    /// is moved rather than copied. Call off the main thread.
    func stage(_ source: URL, move: Bool = false) throws -> URL {
        let folder = outbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        let target = folder.appendingPathComponent(Share.safeName(source.lastPathComponent))
        if move {
            try files.moveItem(at: source, to: target)
        } else {
            try files.copyItem(at: source, to: target)
        }

        return target
    }

    private func resume(_ id: String, from offset: Int64, to device: Device) {
        guard let file = store.offered[id], file.deviceId == device.id else { return }

        let url = URL(fileURLWithPath: file.path)
        var activity = lock.withLock { activities[id] } ?? Activity(.sending, title: url.lastPathComponent, detail: "")
        activity.kind = .sending
        activity.detail = "Resuming to \(device.name)"
        report(id, activity)

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            offer(url, id: id, from: offset, to: device, activity: activity)
        }
    }

    private func offer(
        _ url: URL,
        id: String,
        flyyDropId: String? = nil,
        from offset: Int64,
        to device: Device,
        activity: Activity,
        onBytes: ((Int64) -> Void)? = nil,
        onDone: ((Error?) -> Void)? = nil
    ) {
        let finish: (Error?) -> Void = { [weak self] error in
            // A file the other side never heard of can't be resumed by it.
            let resumable = flyyDropId == nil && !(error is NotOffered)
            var done = activity
            done.date = Date()
            done.progress = nil
            done.kind = error == nil ? .sent : .failed
            done.detail = error == nil
                ? "Sent to \(device.name)"
                : resumable ? "Stopped · resumes when \(device.name) reconnects" : "Couldn't finish sending to \(device.name)"
            if error == nil || !resumable { self?.finishOffer(id, url: url) }
            self?.report(id, done, finished: error == nil || !resumable)
            onDone?(error)
        }

        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              let source = try? FileHandle(forReadingFrom: url)
        else {
            finish(NotOffered(reason: ProtocolError("could not open \(url.lastPathComponent)")))
            return
        }

        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let start = min(max(offset, 0), size)
        let modified = (attributes[.modificationDate] as? Date).map { Int64($0.timeIntervalSince1970 * 1000) }
        let packet = flyyDropId.map { FlyyDrop.file($0, FlyyDrop.Item(name: url.lastPathComponent, size: size)) }
            ?? Share.filePacket(name: url.lastPathComponent, size: size, lastModifiedMillis: modified, transferId: id, offset: start)
        let progress = TransferProgress(total: size, alreadyDone: start)

        do {
            try source.seek(toOffset: UInt64(start))
        } catch {
            try? source.close()
            finish(NotOffered(reason: error))
            return
        }

        let onProgress: (Int64) -> Void = { [weak self] bytes in
            onBytes?(bytes)
            guard let reading = progress.advance(bytes) else { return }

            var moving = activity
            moving.progress = reading
            self?.report(id, moving)
        }

        device.offer(packet, size: size - start, source: source, onProgress: onProgress) { error in
            try? source.close()
            finish(error)
        }
    }

    /// Forgets a finished offer and deletes its outbox copy.
    private func finishOffer(_ id: String, url: URL) {
        store.setOffered(id, nil)
        deleteFromOutbox(url)
    }

    private func deleteFromOutbox(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == outbox.standardizedFileURL else { return }

        try? files.removeItem(at: folder)
    }

    /// Deletes outbox copies that no unfinished transfer needs any more.
    private func removeStaleOutbox() {
        let needed = Set(store.offered.values.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent().standardizedFileURL })
        let folders = (try? files.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil)) ?? []

        for folder in folders where !needed.contains(folder.standardizedFileURL) {
            try? files.removeItem(at: folder)
        }
    }

    // MARK: Receiving

    private func receive(_ packet: NetworkPacket, name: String, size: Int64, transferId: String?, offset: Int64, from device: Device) {
        let partial = transferId.flatMap { store.partial[$0] }.flatMap { $0.deviceId == device.id ? $0 : nil }
        let total = partial?.total ?? offset + size

        let target = partial.flatMap { openForAppend(URL(fileURLWithPath: $0.path), at: offset) }
            ?? (offset == 0 ? reserveFile(Share.safeName(name)) : nil)
        guard let target else {
            onActivity?(Activity(.failed, title: name, detail: "We couldn't save it"))
            return
        }

        let (url, sink) = target
        let key = transferId ?? UUID().uuidString
        var activity = lock.withLock { activities[key] } ?? Activity(.receiving, title: url.lastPathComponent, detail: "")
        activity.kind = .receiving
        activity.detail = "\(partial == nil ? "Receiving" : "Resuming") from \(device.name)"
        let started = report(key, activity)

        // Recorded before any bytes arrive, so if iOS ends the app midway it can still resume.
        if let transferId {
            let expires = Date().addingTimeInterval(TransferStore.keep)
            store.setPartial(transferId, .init(path: url.path, deviceId: device.id, deviceName: device.name, total: total, expires: expires))
        }

        let finish: (Error?) -> Void = { [weak self] error in
            try? sink.close()
            guard let self else { return }

            var done = started
            done.date = Date()
            done.progress = nil

            if error == nil {
                done.kind = .received(url)
                done.detail = "From \(device.name) · \(Bytes.text(total))"
                if let transferId { store.setPartial(transferId, nil) }
                onReceived?(done)
            } else if transferId != nil {
                done.kind = .failed
                done.detail = "Paused · resumes when \(device.name) reconnects"
            } else {
                try? files.removeItem(at: url)
                done.kind = .failed
                done.detail = "Transfer from \(device.name) stopped"
            }

            report(key, done, finished: error == nil || transferId == nil)
        }

        let progress = TransferProgress(total: total, alreadyDone: offset)
        let onProgress: (Int64) -> Void = { [weak self] bytes in
            guard let reading = progress.advance(bytes) else { return }

            var moving = started
            moving.progress = reading
            self?.report(key, moving)
        }

        do {
            try device.receivePayload(packet, into: sink, onProgress: onProgress).whenComplete { result in
                if case .failure(let error) = result { finish(error) } else { finish(nil) }
            }
        } catch {
            finish(error)
        }
    }

    /// Shows `activity` in Recent and remembers it under `id` until the transfer is `finished`.
    @discardableResult
    private func report(_ id: String, _ activity: Activity, finished: Bool = false) -> Activity {
        lock.withLock {
            if finished { activities[id] = nil } else { activities[id] = activity }
        }
        onActivity?(activity)

        return activity
    }

    /// Opens a partly received file to add the rest, if it is as long as the sender thinks.
    private func openForAppend(_ url: URL, at offset: Int64) -> (URL, FileHandle)? {
        guard let handle = try? FileHandle(forWritingTo: url),
              let end = try? handle.seekToEnd(), end == UInt64(offset)
        else { return nil }

        return (url, handle)
    }

    /// Creates an empty file with a name not taken yet, such as "photo (2).jpg".
    private func reserveFile(_ name: String) -> (URL, FileHandle)? {
        lock.withLock {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var url = folder.appendingPathComponent(name)
            var copy = 1

            while files.fileExists(atPath: url.path) {
                copy += 1
                let numbered = "\(base) (\(copy))"
                url = folder.appendingPathComponent(ext.isEmpty ? numbered : "\(numbered).\(ext)")
            }

            guard files.createFile(atPath: url.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: url)
            else { return nil }

            return (url, handle)
        }
    }

    // MARK: Links and text

    private func open(_ link: String, from device: Device) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else {
            // Anything but a web link could launch an app, so only offer it as text.
            paste(link, from: device)
            return
        }

        let activity = Activity(.link(url), title: url.host ?? link, detail: "From \(device.name) · Tap to open")
        onActivity?(activity)
        onReceived?(activity)
    }

    private func paste(_ text: String, from device: Device) {
        DispatchQueue.main.async { UIPasteboard.general.string = text }

        onActivity?(Activity(.text, title: "“\(SharedText(text)?.preview ?? text)”", detail: "Copied from \(device.name)"))
    }
}
