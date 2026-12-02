import FlyyLinkKit
import Foundation

/// FlyyDrop from the share sheet: asks a nearby device that isn't paired to take what was shared, and reports
/// how its owner answered. `drop` is the one authority on what may then go to that device.
final class ShareFlyyDrop: PhonePlugin {
    enum Answer {
        case accepted(FlyyDrop.Offer)
        case declined(FlyyDrop.Reason?)
        case noAnswer
    }

    let incoming: Set<String> = [PacketType.flyyDropResponse, PacketType.flyyDropCancel]

    let drop = FlyyDrop()

    /// The device answered, or never did. Called on any thread.
    var onAnswer: ((Answer) -> Void)?

    private let lock = NSLock()
    private var asking: (id: String, deviceId: String)?

    /// Asks `device` to take `files` and `text`, and returns the files it asked about: only those can follow.
    /// Nil when there is nothing to send.
    func ask(_ device: Device, files: [URL], text: String?) -> [URL]? {
        let readable = files.compactMap { url -> (URL, FlyyDrop.Item)? in
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else { return nil }

            return (url, FlyyDrop.Item(name: url.lastPathComponent, size: size))
        }
        guard !readable.isEmpty || text != nil else { return nil }
        if let text, text.utf16.count > FlyyDrop.maxText { return nil }

        let packet = drop.request(to: device.id, items: readable.map(\.1), text: text)
        guard let id = packet.string("id") else { return nil }

        lock.withLock { asking = (id, device.id) }
        device.send(packet)

        return readable.map(\.0)
    }

    /// Stops waiting for an answer and tells the device.
    func cancel(on devices: DeviceRegistry) {
        let asked = lock.withLock { () -> (id: String, deviceId: String)? in
            defer { asking = nil }
            return asking
        }
        guard let asked, let packet = drop.cancel(asked.id) else { return }

        devices[asked.deviceId]?.send(packet)
    }

    /// Call every few seconds: gives up on a request nobody answered.
    func tick() {
        let expired = Set(drop.expire().map(\.id))
        if finish(where: { expired.contains($0) }) { onAnswer?(.noAnswer) }
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        switch packet.type {
        case PacketType.flyyDropResponse:
            guard let answer = drop.onResponse(from: device.id, packet), finish(where: { $0 == answer.offer.id }) else { return }

            onAnswer?(answer.accepted ? .accepted(answer.offer) : .declined(answer.reason))
        case PacketType.flyyDropCancel:
            guard let offer = drop.onCancel(from: device.id, packet), finish(where: { $0 == offer.id }) else { return }

            onAnswer?(.declined(nil))
        default:
            break
        }
    }

    /// Clears the request when its id matches, so each request is answered once.
    private func finish(where matches: (String) -> Bool) -> Bool {
        lock.withLock {
            guard let id = asking?.id, matches(id) else { return false }

            asking = nil
            return true
        }
    }
}
