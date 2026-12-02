import Combine
import CryptoKit
import FlyyLinkKit
import Foundation

/// What each paired TV or computer is playing, for the remotes to show and control. Mirrors RemoteMediaPlugin.kt.
final class RemoteMediaPlugin: PhonePlugin, ObservableObject {
    let incoming: Set<String> = [PacketType.mpris]
    let outgoing: Set<String> = [PacketType.mprisRequest]

    /// The player that matters on each device: the one playing, or else the first with a title.
    @Published private(set) var playing: [String: MediaPlayer] = [:]

    /// Album art the devices sent, by its address.
    @Published private(set) var artwork: [String: URL] = [:]

    /// Every player on each device, by device id and then player name. Guarded by `lock`.
    private var players: [String: [String: MediaPlayer]] = [:]
    private var askedForArt: Set<String> = []
    private let lock = NSLock()
    private let files = FileManager.default
    private let artFolder: URL

    init() {
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first ?? files.temporaryDirectory
        artFolder = caches.appendingPathComponent("RemoteArt", isDirectory: true)
        try? files.createDirectory(at: artFolder, withIntermediateDirectories: true)
    }

    func onPaired(_ device: Device) {
        guard Self.isRemote(device) else { return }

        device.send(MediaRequest.playerList().toPacket())
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        guard Self.isRemote(device) else { return }

        if let url = Media.albumArtUrl(packet) {
            if packet.payloadSize != nil { receiveArt(packet, url: url, from: device) }
        } else if let names = Media.playerList(packet) {
            lock.withLock { players[device.id] = players[device.id, default: [:]].filter { names.contains($0.key) } }
            names.forEach { device.send(MediaRequest.nowPlaying($0).toPacket()) }
            publish()
        } else if let player = MediaPlayer(packet: packet) {
            lock.withLock { players[device.id, default: [:]][player.name] = player }
            publish()
            askForArt(player, from: device)
        }
    }

    func press(_ action: MediaAction, on device: Device) {
        guard let player = playing[device.id] else { return }

        device.send(MediaRequest.action(player.name, action).toPacket())
    }

    func seek(to position: Int64, on device: Device) {
        guard let player = playing[device.id] else { return }

        device.send(MediaRequest.seek(player.name, to: position).toPacket())
    }

    func forget(_ deviceId: String) {
        lock.withLock { _ = players.removeValue(forKey: deviceId) }
        publish()
    }

    static func isRemote(_ device: Device) -> Bool {
        let type = device.link.identity.deviceType

        return type == .tv || type.isComputer
    }

    private func askForArt(_ player: MediaPlayer, from device: Device) {
        guard let url = player.albumArtUrl else { return }

        let target = artFile(url)
        if files.fileExists(atPath: target.path) {
            DispatchQueue.main.async {
                if self.artwork[url] != target { self.artwork[url] = target }
            }
            return
        }

        let first = lock.withLock { askedForArt.insert(url).inserted }
        if first { device.send(MediaRequest.albumArt(player.name, url: url).toPacket()) }
    }

    private func receiveArt(_ packet: NetworkPacket, url: String, from device: Device) {
        let target = artFile(url)
        let partial = target.appendingPathExtension("part")

        guard files.createFile(atPath: partial.path, contents: nil),
              let sink = try? FileHandle(forWritingTo: partial),
              let download = try? device.receivePayload(packet, into: sink)
        else {
            try? files.removeItem(at: partial)
            lock.withLock { _ = askedForArt.remove(url) }
            return
        }

        download.whenComplete { [self] result in
            try? sink.close()

            guard case .success = result else {
                try? files.removeItem(at: partial)
                lock.withLock { _ = askedForArt.remove(url) }
                return
            }

            try? files.removeItem(at: target)
            try? files.moveItem(at: partial, to: target)
            DispatchQueue.main.async { self.artwork[url] = target }
        }
    }

    private func artFile(_ url: String) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(url.utf8))

        return artFolder.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    private func publish() {
        let picked = lock.withLock {
            players.compactMapValues { byName -> MediaPlayer? in
                let all = byName.values.sorted { $0.name < $1.name }
                return all.first { $0.isPlaying } ?? all.first
            }
        }

        DispatchQueue.main.async { self.playing = picked }
    }
}
