import FlyyLinkKit
import Foundation

/// Finds other devices and keeps a link to each: discovery, TLS with pinned certificates through `LanLink`,
/// pairing through `Device`, and packets from paired devices handed to the plugins. The app and the Share
/// extension each run one. Callbacks run on any thread.
final class LinkEngine: @unchecked Sendable {
    /// The connected devices or one of their pairing states changed.
    var onChange: (() -> Void)?

    /// A device asks to pair. Show its code and accept or reject it.
    var onPairRequest: ((Device) -> Void)?

    /// iOS stopped, or let again, FlyyLink reach the local network.
    var onBlockedChange: ((Bool) -> Void)?

    /// Runs every few seconds, for plugins that expire requests.
    var onTick: (() -> Void)?

    /// Starting failed, with a message for the user.
    var onError: ((String) -> Void)?

    let local: LocalDevice
    let devices: DeviceRegistry
    let known = KnownDevices()
    let trustStore = DefaultsTrustStore(defaults: AppGroup.defaults)

    /// How often the iPhone calls out and checks its links.
    static let tickSeconds = 5

    /// Every this many ticks the whole local network hears from us.
    private static let sweepEvery = 3

    private let plugins: PluginSet
    private let advertised: Advertised
    private let guests: GuestAccess?
    private let queue = DispatchQueue(label: "com.toneflix.flyylink.engine")
    private var link: LanLink?
    private var running = false
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var blocked = false

    /// `advertised` is what to announce when it isn't what the plugins add up to, as in the Share extension.
    init(
        local: LocalDevice = .shared,
        devices: DeviceRegistry = DeviceRegistry(),
        plugins: PluginSet,
        guests: GuestAccess? = nil,
        advertised: Advertised? = nil
    ) {
        self.local = local
        self.devices = devices
        self.plugins = plugins
        self.guests = guests
        self.advertised = advertised ?? plugins.advertised
    }

    var paired: [Device] { devices.all.filter(\.isPaired) }

    // MARK: Running

    /// Starts finding and connecting to devices, or calls out again if it already runs.
    func start() {
        queue.async { [self] in
            guard !running else {
                callOut(sweep: true)
                return
            }

            do {
                let link = try self.link ?? makeLink()
                self.link = link
                try link.start()

                running = true
                startTimer()
                callOut(sweep: true)
            } catch {
                onError?("FlyyLink couldn't start: \(error)")
            }
        }
    }

    /// Closes every link and stops listening, as iOS would soon do anyway once the app is in the background.
    /// The LanLink itself stays, because connections still finishing their handshake refer to it.
    func stop() {
        queue.async { [self] in
            running = false
            timer?.cancel()
            timer = nil
            link?.stop()
            devices.removeAll().forEach { $0.link.close(reason: "FlyyLink went to the background") }
            onChange?()
        }
    }

    private func makeLink() throws -> LanLink {
        // Making the certificate the first time is slow, which is why this runs on the queue.
        let certificate = try local.loadCertificate()
        let devices = devices

        return try LanLink(
            identityProvider: { [local, advertised] in local.identity(advertised) },
            certificate: certificate,
            trustStore: trustStore,
            isConnected: { devices[$0]?.link.isOpen == true }
        ) { [weak self] deviceLink in
            // Made right away on the network thread so no early packet is missed.
            self?.linked(deviceLink, certificate: certificate)
        }
    }

    /// Calls out to every device now, for when the user is waiting for one.
    func refresh() {
        queue.async { [self] in callOut(sweep: true) }
    }

    /// Forgets a paired device that isn't connected, so it has to pair again.
    func forget(_ id: String) {
        trustStore.forget(id)
        known.forget(id)
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Self.tickSeconds), repeating: .seconds(Self.tickSeconds))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        ticks += 1
        devices.all.forEach { $0.tick() }
        callOut(sweep: ticks % Self.sweepEvery == 0)
        onTick?()
    }

    // MARK: Discovery

    /// Announces us to paired devices that aren't connected, and with `sweep` to everyone on the network,
    /// and connects straight to paired devices where they were last seen.
    private func callOut(sweep: Bool) {
        guard running, let link, let port = link.tcpPort else { return }

        // Reaches everyone at once when Apple's multicast entitlement is in the build; otherwise iOS drops it.
        link.broadcastIdentity()

        var identity = local.identity(advertised)
        identity.tcpPort = port
        guard let datagram = try? identity.announcement().serialize() else { return }

        let missing = known.all.filter { devices[$0.id]?.link.isOpen != true }
        var hosts = missing.map(\.host)
        if sweep { hosts += UnicastAnnouncer.localHosts().filter { !hosts.contains($0) } }

        let result = UnicastAnnouncer(port: FlyyLinkKit.udpPort).announce(datagram, to: hosts)
        if sweep, result != .nothingToSend { setBlocked(result == .blocked) }

        guard sweep else { return }

        for entry in missing {
            guard let port = entry.port else { continue }

            let peer = DeviceIdentity(deviceId: entry.id, deviceName: entry.name, deviceType: entry.deviceType, tcpPort: port)
            link.connect(to: peer, host: entry.host)
        }
    }

    private func setBlocked(_ isBlocked: Bool) {
        guard isBlocked != blocked else { return }

        blocked = isBlocked
        onBlockedChange?(isBlocked)
    }

    // MARK: Devices

    private func linked(_ deviceLink: DeviceLink, certificate: DeviceCertificate) {
        let device = Device(
            link: deviceLink,
            ownCertificate: certificate,
            trustStore: trustStore,
            guests: guests,
            canPair: local.type.pairs(with: deviceLink.identity.deviceType),
            ownFeatures: { [advertised] in advertised.phoneFeatures }
        )
        device.delegate = self
        device.start()

        queue.async { [self] in add(device) }
    }

    private func add(_ device: Device) {
        guard running else {
            device.link.close(reason: "FlyyLink is stopping")
            return
        }

        if let existing = devices[device.id], existing !== device,
           DeviceLink.keepsExisting(existing.link, over: device.link, ownDeviceId: local.id) {
            device.link.close(reason: "both sides connected at once; kept the other link")
            return
        }

        if let old = devices.insert(device), old !== device { old.link.close(reason: "replaced by a newer link") }
        if device.isPaired {
            known.remember(device)
            plugins.router.onPaired(device)
        }

        onChange?()
    }

    private func remove(_ device: Device) {
        guard devices.remove(device) else { return }

        onChange?()
    }
}

extension LinkEngine: DeviceDelegate {
    func devicePairRequested(_ device: Device, code: String) {
        onPairRequest?(device)
        onChange?()
    }

    func device(_ device: Device, pairStateChanged state: PairState) {
        switch state {
        case .paired:
            known.remember(device)
            plugins.router.onPaired(device)
        case .notPaired:
            known.forget(device.id)
        case .requested, .requestedByPeer:
            break
        }

        onChange?()
    }

    func device(_ device: Device, received packet: NetworkPacket) {
        guard packet.type != PacketType.features else {
            plugins.router.onFeaturesChanged(device)
            onChange?()
            return
        }

        plugins.router.dispatch(packet, from: device)
    }

    func deviceDisconnected(_ device: Device) {
        queue.async { [self] in remove(device) }
    }
}
