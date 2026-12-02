import CoreBluetooth
import Foundation

/// Shows the iPhone's notifications on a Windows PC over Bluetooth. The PC offers a small Bluetooth LE service
/// naming itself; connecting to it with ANCS required makes iOS bond and ask to share notifications, and the PC
/// then reads them through Apple's Notification Center Service. The iPhone sends nothing itself. Calls and texts
/// go over classic Bluetooth once the PC is paired in Windows settings.
@MainActor
final class PcBluetoothLink: NSObject, ObservableObject {
    struct PC: Identifiable, Equatable {
        let id: UUID
        var name: String
        var computerId: String?
    }

    enum Status: Equatable {
        case off
        case unauthorized
        case idle
        case searching
        case connecting(String)
        case linked(String)
        case waiting(String)
    }

    static let service = CBUUID(string: "946c5117-124b-4939-8f61-9a03639850a4")
    static let info = CBUUID(string: "946c5117-124b-4939-8f61-9a03639850a5")

    @Published private(set) var status = Status.idle
    @Published private(set) var found: [PC] = []
    @Published private(set) var linked: PC?

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var wantsSearch = false
    private let defaults = AppGroup.defaults

    override init() {
        super.init()
        linked = Self.load(from: defaults)
    }

    /// Starts Bluetooth only once a PC is linked or the user looks for one, so the permission prompt has a reason.
    func resume() {
        guard linked != nil else { return }

        makeCentral()
    }

    func search() {
        wantsSearch = true
        found = []
        makeCentral()
        scanIfReady()
    }

    func stopSearching() {
        wantsSearch = false
        central?.stopScan()
        refreshStatus()
    }

    /// Links to a PC found nearby and keeps reconnecting to it.
    func link(_ pc: PC) {
        guard let central, let peripheral = peripherals[pc.id] else { return }

        stopSearching()
        linked = pc
        save()
        connect(peripheral, with: central)
    }

    func forget() {
        if let id = linked?.id, let peripheral = peripherals[id] { central?.cancelPeripheralConnection(peripheral) }

        linked = nil
        save()
        refreshStatus()
    }

    private func makeCentral() {
        guard central == nil else { return }

        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "pc-link"])
    }

    private func scanIfReady() {
        guard wantsSearch, let central, central.state == .poweredOn else { return }

        central.scanForPeripherals(withServices: [Self.service])
        status = .searching
    }

    /// A pending connect never times out, so iOS reconnects by itself whenever the PC is back in range.
    private func connect(_ peripheral: CBPeripheral, with central: CBCentralManager) {
        peripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: [CBConnectPeripheralOptionRequiresANCS: true])
        status = .connecting(linked?.name ?? "your PC")
    }

    private func reconnectLinked() {
        guard let central, central.state == .poweredOn, let pc = linked else { return }

        let peripheral = peripherals[pc.id] ?? central.retrievePeripherals(withIdentifiers: [pc.id]).first
        guard let peripheral else {
            status = .waiting(pc.name)
            return
        }

        if peripheral.state == .connected {
            status = .linked(pc.name)
        } else {
            connect(peripheral, with: central)
        }
    }

    private func refreshStatus() {
        guard let central else {
            status = .idle
            return
        }

        switch central.state {
        case .poweredOff: status = .off
        case .unauthorized: status = .unauthorized
        case .poweredOn:
            if wantsSearch {
                status = .searching
            } else if let pc = linked {
                status = peripherals[pc.id]?.state == .connected ? .linked(pc.name) : .waiting(pc.name)
            } else {
                status = .idle
            }
        default: status = .idle
        }
    }

    private func save() {
        guard let linked else {
            defaults.removeObject(forKey: Keys.id)
            defaults.removeObject(forKey: Keys.name)
            return
        }

        defaults.set(linked.id.uuidString, forKey: Keys.id)
        defaults.set(linked.name, forKey: Keys.name)
    }

    private static func load(from defaults: UserDefaults) -> PC? {
        guard let text = defaults.string(forKey: Keys.id), let id = UUID(uuidString: text) else { return nil }

        return PC(id: id, name: defaults.string(forKey: Keys.name) ?? "PC")
    }

    /// The PC's `{"id", "name"}` from its info characteristic.
    private static func parse(_ data: Data) -> (id: String?, name: String?) {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        return (json?["id"] as? String, json?["name"] as? String)
    }

    private enum Keys {
        static let id = "pcLinkPeripheral"
        static let name = "pcLinkName"
    }
}

extension PcBluetoothLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            refreshStatus()
            scanIfReady()
            reconnectLinked()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []

        MainActor.assumeIsolated {
            for peripheral in restored {
                peripherals[peripheral.identifier] = peripheral
                peripheral.delegate = self
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String

        MainActor.assumeIsolated {
            peripherals[peripheral.identifier] = peripheral
            let name = advertised ?? peripheral.name ?? "PC"

            if let index = found.firstIndex(where: { $0.id == peripheral.identifier }) {
                found[index].name = name
            } else {
                found.append(PC(id: peripheral.identifier, name: name))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == linked?.id else { return }

            status = .linked(linked?.name ?? "your PC")
            peripheral.discoverServices([Self.service])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == linked?.id else { return }

            // Failing straight away usually means the user turned down pairing, so don't ask again at once.
            status = .waiting(linked?.name ?? "your PC")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, peripheral.identifier == self.linked?.id, peripheral.state == .disconnected else { return }

                self.connect(peripheral, with: central)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == linked?.id else { return }

            connect(peripheral, with: central)
            status = .waiting(linked?.name ?? "your PC")
        }
    }
}

extension PcBluetoothLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return }

            peripheral.discoverCharacteristics([Self.info], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard let info = service.characteristics?.first(where: { $0.uuid == Self.info }) else { return }

            peripheral.readValue(for: info)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.info, let data = characteristic.value, linked?.id == peripheral.identifier else { return }

            let info = Self.parse(data)
            if let name = info.name { linked?.name = name }
            linked?.computerId = info.id
            save()
            status = .linked(linked?.name ?? "your PC")
        }
    }
}
