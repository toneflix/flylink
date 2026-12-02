import FlyyLinkKit
import Foundation

/// Sends what was shared to a paired device. It runs its own link engine with the app's identity, so to the
/// computer it is simply this iPhone connecting again.
@MainActor
final class ShareModel: ObservableObject {
    struct Target: Identifiable, Equatable {
        let id: String
        let name: String
        let type: DeviceType
        let isConnected: Bool
    }

    enum Stage: Equatable {
        case loading
        case choosing
        case connecting(String)
        case sending(String, TransferProgress.Snapshot?)
        case sent(String)
        case failed(String)
    }

    @Published private(set) var stage = Stage.loading
    @Published private(set) var targets: [Target] = []
    @Published private(set) var items = SharedItems()

    /// How long to wait for a paired device that hasn't connected yet.
    private static let connectTimeout: UInt64 = 15_000_000_000

    private let engine = LinkEngine(plugins: PluginSet([]), advertised: LocalDevice.shared.advertised)
    private let done: () -> Void
    private let cancel: () -> Void
    private var waitingFor: String?

    init(providers: [NSItemProvider], done: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.done = done
        self.cancel = cancel

        engine.onChange = { [weak self] in Task { @MainActor in self?.devicesChanged() } }
        engine.start()
        devicesChanged()

        Task {
            items = await SharedItems.load(providers)
            stage = items.isEmpty ? .failed("There's nothing here FlyyLink can send.") : .choosing
        }
    }

    func send(to target: Target) {
        guard stage == .choosing else { return }

        guard let device = engine.devices[target.id], device.isPaired else {
            wait(for: target)
            return
        }

        deliver(to: device)
    }

    func close() {
        engine.stop()
        items.removeCopies()
        cancel()
    }

    private func wait(for target: Target) {
        waitingFor = target.id
        stage = .connecting(target.name)
        engine.refresh()

        Task {
            try? await Task.sleep(nanoseconds: Self.connectTimeout)
            guard waitingFor == target.id else { return }

            waitingFor = nil
            stage = .failed("We couldn't reach \(target.name). Make sure it's on and on the same Wi-Fi.")
        }
    }

    private func devicesChanged() {
        let connected = Set(engine.paired.map(\.id))
        targets = engine.known.all.map {
            Target(id: $0.id, name: $0.name, type: $0.deviceType, isConnected: connected.contains($0.id))
        }

        if let id = waitingFor, let device = engine.devices[id], device.isPaired {
            waitingFor = nil
            deliver(to: device)
        }
    }

    private func deliver(to device: Device) {
        let name = device.name
        let items = items
        stage = .sending(name, nil)

        Task.detached { [weak self] in
            if let text = items.text.flatMap(SharedText.init), !device.send(text.packet) {
                await self?.finished(name, error: ProtocolError("\(name) isn't taking links right now"))
                return
            }

            let error = await Self.sendFiles(items.files, to: device) { reading in
                Task { @MainActor in self?.stage = .sending(name, reading) }
            }

            await self?.finished(name, error: error)
        }
    }

    private func finished(_ name: String, error: Error?) async {
        stage = error == nil ? .sent(name) : .failed("Not everything reached \(name). Please try again.")
        guard error == nil else { return }

        // Gives the last packet time to leave before the link closes, and the user a moment to see it went.
        try? await Task.sleep(nanoseconds: 900_000_000)
        engine.stop()
        items.removeCopies()
        done()
    }

    /// Sends the files one after another, so a big batch never runs out of payload ports.
    private nonisolated static func sendFiles(
        _ files: [URL],
        to device: Device,
        onProgress: @escaping (TransferProgress.Snapshot) -> Void
    ) async -> Error? {
        let sizes = files.map { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.int64Value ?? 0 }
        let progress = TransferProgress(total: sizes.reduce(0, +))

        for (url, size) in zip(files, sizes) {
            let error = await send(url, size: size, to: device) { bytes in
                if let reading = progress.advance(bytes) { onProgress(reading) }
            }
            if let error { return error }
        }

        return nil
    }

    private nonisolated static func send(_ url: URL, size: Int64, to device: Device, onBytes: @escaping (Int64) -> Void) async -> Error? {
        guard let source = try? FileHandle(forReadingFrom: url) else { return ProtocolError("could not open \(url.lastPathComponent)") }

        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
            .map { Int64($0.timeIntervalSince1970 * 1000) }
        let packet = Share.filePacket(name: url.lastPathComponent, size: size, lastModifiedMillis: modified)

        return await withCheckedContinuation { continuation in
            device.offer(packet, size: size, source: source, onProgress: onBytes) { error in
                try? source.close()
                continuation.resume(returning: error)
            }
        }
    }
}
