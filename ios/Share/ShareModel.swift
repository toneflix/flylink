import FlyyLinkKit
import Foundation

/// Sends what was shared to a paired device, or FlyyDrops it to one nearby. It runs its own link engine with the
/// app's identity, so to the computer it is simply this iPhone connecting again.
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
        case asking(String)
        case sending(String, TransferProgress.Snapshot?)
        case sent(String)
        case failed(String)
    }

    @Published private(set) var stage = Stage.loading
    @Published private(set) var targets: [Target] = []
    /// Devices nearby that aren't paired but take FlyyDrops.
    @Published private(set) var nearby: [Target] = []
    @Published private(set) var items = SharedItems()

    /// How long to wait for a paired device that hasn't connected yet.
    private static let connectTimeout: UInt64 = 15_000_000_000

    private let flyyDrops: ShareFlyyDrop
    private let engine: LinkEngine
    private let done: () -> Void
    private let cancel: () -> Void
    private var waitingFor: String?
    /// The files a FlyyDrop asked about, which are all it may send once accepted.
    private var askedFiles: [URL] = []

    init(providers: [NSItemProvider], done: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.done = done
        self.cancel = cancel
        let flyyDrops = ShareFlyyDrop()
        self.flyyDrops = flyyDrops
        engine = LinkEngine(plugins: PluginSet([flyyDrops]), guests: flyyDrops.drop, advertised: LocalDevice.shared.advertised)

        flyyDrops.onAnswer = { [weak self] answer in Task { @MainActor in self?.answered(answer) } }
        engine.onTick = { flyyDrops.tick() }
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

    /// Asks a nearby device that isn't paired to take it. Its owner accepts or declines.
    func flyyDrop(to target: Target) {
        guard stage == .choosing, let device = engine.devices[target.id] else { return }

        let text = items.text.flatMap(SharedText.init)?.text
        guard let files = flyyDrops.ask(device, files: items.files, text: text) else { return }

        askedFiles = files
        stage = .asking(target.name)
    }

    /// Stops waiting for a FlyyDrop to be accepted, to pick another device.
    func stopAsking() {
        flyyDrops.cancel(on: engine.devices)
        stage = .choosing
    }

    /// Back to the devices after something went wrong.
    func chooseAgain() {
        guard !items.isEmpty else { return }

        stage = .choosing
    }

    func close() {
        flyyDrops.cancel(on: engine.devices)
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
        let known = engine.known.all
        targets = known.map {
            Target(id: $0.id, name: $0.name, type: $0.deviceType, isConnected: connected.contains($0.id))
        }
        nearby = engine.devices.all
            .filter { device in
                !device.isPaired
                    && device.link.identity.incomingCapabilities.contains(PacketType.flyyDropRequest)
                    && !known.contains { $0.id == device.id }
            }
            .map { Target(id: $0.id, name: $0.name, type: $0.link.identity.deviceType, isConnected: true) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if let id = waitingFor, let device = engine.devices[id], device.isPaired {
            waitingFor = nil
            deliver(to: device)
        }
    }

    private func answered(_ answer: ShareFlyyDrop.Answer) {
        guard case .asking(let name) = stage else { return }

        switch answer {
        case .accepted(let offer):
            guard let device = engine.devices[offer.deviceId] else {
                stage = .failed("We lost \(name). Please try again.")
                return
            }
            deliver(to: device, flyyDropId: offer.id, files: askedFiles)
        case .declined(.unavailable?):
            stage = .failed("\(name) isn't taking FlyyDrops right now.")
        case .declined(.busy?):
            stage = .failed("\(name) is busy with another request.")
        case .declined:
            stage = .failed("\(name) declined.")
        case .noAnswer:
            stage = .failed("\(name) didn't answer.")
        }
    }

    /// Sends the text and files. With `flyyDropId` they belong to an accepted FlyyDrop.
    private func deliver(to device: Device, flyyDropId: String? = nil, files: [URL]? = nil) {
        let name = device.name
        var items = items
        if let files { items.files = files }
        stage = .sending(name, nil)

        Task.detached { [weak self] in
            if let text = items.text.flatMap(SharedText.init) {
                let packet = flyyDropId.map { FlyyDrop.text($0, text.text) } ?? text.packet
                if !device.send(packet) {
                    await self?.finished(name, error: ProtocolError("\(name) isn't taking links right now"))
                    return
                }
            }

            let error = await Self.sendFiles(items.files, to: device, flyyDropId: flyyDropId) { reading in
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
        flyyDropId: String?,
        onProgress: @escaping (TransferProgress.Snapshot) -> Void
    ) async -> Error? {
        let sizes = files.map { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.int64Value ?? 0 }
        let progress = TransferProgress(total: sizes.reduce(0, +))

        for (url, size) in zip(files, sizes) {
            let packet = flyyDropId.map { FlyyDrop.file($0, FlyyDrop.Item(name: url.lastPathComponent, size: size)) }
                ?? filePacket(url, size: size)
            let error = await send(url, packet: packet, size: size, to: device) { bytes in
                if let reading = progress.advance(bytes) { onProgress(reading) }
            }
            if let error { return error }
        }

        return nil
    }

    private nonisolated static func filePacket(_ url: URL, size: Int64) -> NetworkPacket {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
            .map { Int64($0.timeIntervalSince1970 * 1000) }

        return Share.filePacket(name: url.lastPathComponent, size: size, lastModifiedMillis: modified)
    }

    private nonisolated static func send(
        _ url: URL,
        packet: NetworkPacket,
        size: Int64,
        to device: Device,
        onBytes: @escaping (Int64) -> Void
    ) async -> Error? {
        guard let source = try? FileHandle(forReadingFrom: url) else { return ProtocolError("could not open \(url.lastPathComponent)") }

        return await withCheckedContinuation { continuation in
            device.offer(packet, size: size, source: source, onProgress: onBytes) { error in
                try? source.close()
                continuation.resume(returning: error)
            }
        }
    }
}
