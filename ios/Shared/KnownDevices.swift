import FlyyLinkKit
import Foundation

/// Paired devices and where they were last reached, so the iPhone can call them straight away
/// and the Share extension can list them before they connect.
final class KnownDevices: @unchecked Sendable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: String
        var name: String
        var type: String
        var host: String
        var port: UInt16?

        var deviceType: DeviceType { DeviceType(rawValue: type) ?? .desktop }
    }

    private let defaults: UserDefaults
    private let key = "knownDevices"
    private let lock = NSLock()

    init(defaults: UserDefaults = AppGroup.defaults) {
        self.defaults = defaults
    }

    var all: [Entry] {
        lock.withLock { Array(read().values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
    }

    func remember(_ device: Device) {
        let identity = device.link.identity
        let entry = Entry(
            id: device.id,
            name: device.name,
            type: identity.deviceType.rawValue,
            host: device.link.host,
            port: identity.tcpPort
        )

        change { $0[entry.id] = entry }
    }

    func forget(_ id: String) {
        change { $0[id] = nil }
    }

    private func change(_ update: (inout [String: Entry]) -> Void) {
        lock.withLock {
            var entries = read()
            update(&entries)
            defaults.set(try? JSONEncoder().encode(entries), forKey: key)
        }
    }

    private func read() -> [String: Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
}
