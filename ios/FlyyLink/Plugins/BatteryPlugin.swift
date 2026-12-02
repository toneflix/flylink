import FlyyLinkKit
import UIKit

/// Tells paired devices how much charge this iPhone has, and keeps each computer's own level for its card.
final class BatteryPlugin: PhonePlugin {
    let incoming: Set<String> = [PacketType.battery, PacketType.batteryRequest]
    let outgoing: Set<String> = [PacketType.battery, PacketType.batteryRequest]

    /// A device's level changed. Called on any thread.
    var onChange: (() -> Void)?

    private let devices: DeviceRegistry
    private let lock = NSLock()
    private var levels: [String: BatteryStatus] = [:]
    private var own: BatteryStatus?
    private var observers: [NSObjectProtocol] = []

    init(devices: DeviceRegistry) {
        self.devices = devices
    }

    /// Starts watching this iPhone's battery. Call on the main thread.
    @MainActor
    func start() {
        guard observers.isEmpty else { return }

        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        let names = [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ownChanged() }
            }
        }
        ownChanged()
    }

    func status(for deviceId: String) -> BatteryStatus? {
        lock.withLock { levels[deviceId] }
    }

    func onPaired(_ device: Device) {
        device.send(BatteryStatus.request())
        if let own = lock.withLock({ own }) { device.send(own.toPacket()) }
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        if packet.type == PacketType.batteryRequest {
            if let own = lock.withLock({ own }) { device.send(own.toPacket()) }
            return
        }

        guard let status = BatteryStatus(packet: packet) else { return }

        lock.withLock { levels[device.id] = status }
        onChange?()
    }

    /// Reads this iPhone's level and sends it to every paired device when it moves.
    @MainActor
    private func ownChanged() {
        let device = UIDevice.current
        guard device.batteryState != .unknown, device.batteryLevel >= 0 else { return }

        let charging = device.batteryState == .charging || device.batteryState == .full
        let status = BatteryStatus.of(charge: Int((device.batteryLevel * 100).rounded()), isCharging: charging)
        let changed = lock.withLock { () -> Bool in
            guard own != status else { return false }

            own = status
            return true
        }
        guard changed else { return }

        devices.all.filter(\.isPaired).forEach { $0.send(status.toPacket()) }
    }
}
