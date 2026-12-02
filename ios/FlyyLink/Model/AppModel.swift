import FlyyLinkKit
import SwiftUI
import UIKit

/// What the screens show for one connected device.
struct DeviceState: Identifiable, Equatable {
    let id: String
    let name: String
    let type: DeviceType
    let pairState: PairState
    let code: String?
    let battery: BatteryStatus?
    /// Runs FlyyLink with FlyyDrop, so files can go to it without pairing.
    let canFlyyDrop: Bool
    /// Phones never pair with each other.
    let canPair: Bool
    /// What the device has turned on. Everything, for devices that don't say.
    let features: PhoneFeatures

    var isPaired: Bool { pairState == .paired }

    var isComputer: Bool { type.isComputer }

    var isTv: Bool { type == .tv }

    var isPhone: Bool { type.isPhone }
}

/// The app's state and actions. Owns the link engine and its plugins; views read it and call into it.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var devices: [DeviceState] = []
    /// Every paired device, connected or not.
    @Published private(set) var known: [KnownDevices.Entry] = []
    @Published private(set) var recent: [Activity] = []
    @Published private(set) var flyyDropAsks: [FlyyDropAsk] = []
    /// Our FlyyDrops, by the id of the device they go to.
    @Published private(set) var flyyDropSends: [String: FlyyDropSend] = [:]
    @Published private(set) var flyyDropReceiving = FlyyDrop.Receiving.off
    /// When "Everyone for 10 minutes" ends.
    @Published private(set) var flyyDropUntil: Date?
    /// iOS isn't letting FlyyLink reach the local network, so nothing can be found.
    @Published private(set) var localNetworkBlocked = false
    @Published private(set) var error: String?
    /// A received file or link the user asked to open.
    @Published var opening: URL?

    /// The paired device the home screen shows when there are several. Kept across launches.
    @Published var focusedId: String? = UserDefaults.standard.string(forKey: "focusedDevice") {
        didSet { UserDefaults.standard.set(focusedId, forKey: "focusedDevice") }
    }

    /// What other devices call this iPhone.
    @Published private(set) var deviceName: String

    let local = LocalDevice.shared
    let share: SharePlugin
    let flyyDropPlugin: FlyyDropPlugin
    let battery: BatteryPlugin
    let remote: ComputerRemotePlugin
    let remoteMedia: RemoteMediaPlugin
    let clipboard: ClipboardPlugin
    let photos: PhotoLibraryPlugin
    let playOnTv: PlayOnTvModel
    let pcLink = PcBluetoothLink()

    private let registry: DeviceRegistry
    private let engine: LinkEngine
    private let notifier = Notifier()
    private var running = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Waits in the background for the last transfer before closing the links.
    private var waiting: Task<Void, Never>?

    private init() {
        let registry = DeviceRegistry()
        let share = SharePlugin()
        let flyyDrop = FlyyDropPlugin(share: share, devices: registry)
        let battery = BatteryPlugin(devices: registry)
        let remote = ComputerRemotePlugin()
        let remoteMedia = RemoteMediaPlugin()
        let clipboard = ClipboardPlugin(devices: registry)
        let photos = PhotoLibraryPlugin()
        // What every feature accepts, sends and provides is what this iPhone announces.
        let plugins = PluginSet([share, flyyDrop, battery, remote, remoteMedia, clipboard, photos])

        self.registry = registry
        self.share = share
        self.flyyDropPlugin = flyyDrop
        self.battery = battery
        self.remote = remote
        self.remoteMedia = remoteMedia
        self.clipboard = clipboard
        self.photos = photos
        playOnTv = PlayOnTvModel(finder: { await PhoneTvFinder.search() }, searchesNow: false)
        deviceName = LocalDevice.shared.name
        engine = LinkEngine(devices: registry, plugins: plugins, guests: flyyDrop.drop)
        local.advertised = plugins.advertised

        wire()
        restoreFlyyDrop()
        share.restore()
        battery.start()
        pcLink.resume()
    }

    // MARK: Devices

    /// Paired devices, sorted by name.
    var paired: [DeviceState] { devices.filter(\.isPaired) }

    /// The device the home screen shows: the one picked, or else the first paired one.
    var focused: DeviceState? {
        DeviceFocus(preferredId: focusedId).pick(paired, id: \.id, name: \.name)
    }

    /// Devices nearby that can be paired or FlyyDropped to.
    var nearby: [DeviceState] {
        devices.filter { !$0.isPaired && ($0.canPair || $0.canFlyyDrop) }
    }

    /// The open pair request, ours or theirs.
    var pairing: DeviceState? {
        devices.first { $0.pairState == .requestedByPeer } ?? devices.first { $0.pairState == .requested }
    }

    /// A connected device, for plugins and other features. Safe from any thread.
    nonisolated func device(_ id: String) -> Device? { registry[id] }

    @discardableResult
    nonisolated func send(_ packet: NetworkPacket, to id: String) -> Bool {
        registry[id]?.send(packet) ?? false
    }

    func requestPair(_ id: String) { onDevice(id) { $0.requestPair() } }

    func accept(_ id: String) { onDevice(id) { $0.accept() } }

    func reject(_ id: String) { onDevice(id) { $0.reject() } }

    /// Unpairs a device, telling it when it is connected.
    func unpair(_ id: String) {
        if registry[id] != nil {
            onDevice(id) { $0.unpair() }
        } else {
            engine.forget(id)
            publish()
        }
    }

    func isConnected(_ id: String) -> Bool { devices.contains { $0.id == id } }

    /// Calls out to every device now.
    func refresh() { engine.refresh() }

    /// Renames this iPhone. Devices that are connected now see the new name when they next connect.
    func rename(_ name: String) {
        local.name = name
        deviceName = local.name
    }

    private func onDevice(_ id: String, _ action: @escaping (Device) -> Void) {
        guard let device = registry[id] else { return }

        DispatchQueue.global(qos: .userInitiated).async { action(device) }
    }

    // MARK: Sharing

    /// Sends files to a paired device. Each goes to the outbox first, so it can resume if the link drops.
    /// `owned` files are the app's own temporary copies, which are moved instead of copied.
    func sendFiles(_ urls: [URL], to id: String, owned: Bool = false) {
        guard let device = registry[id] else { return }

        let share = share
        DispatchQueue.global(qos: .userInitiated).async {
            for url in urls {
                guard let staged = try? Self.stage(url, with: share, move: owned) else { continue }

                share.send(staged, to: device)
            }
        }
    }

    /// Sends a web link to open, or other text to land on the clipboard.
    func sendText(_ text: String, to id: String) {
        guard let device = registry[id] else { return }

        let share = share
        DispatchQueue.global(qos: .userInitiated).async { share.send(text: text, to: device) }
    }

    /// Copies a picked file into the outbox, reading security-scoped files from Files the right way.
    private nonisolated static func stage(_ url: URL, with share: SharePlugin, move: Bool = false) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        return try share.stage(url, move: move)
    }

    func dismissError() { error = nil }

    func clearRecent() {
        recent.removeAll { !$0.isInProgress }
    }

    // MARK: FlyyDrop

    func setFlyyDropReceiving(_ mode: FlyyDrop.Receiving) {
        flyyDropPlugin.drop.receiving = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "flyyDropReceiving")
        UserDefaults.standard.set(flyyDropPlugin.drop.receivingUntil, forKey: "flyyDropUntil")
        publishFlyyDropReceiving()
    }

    /// Asks a nearby device to take these files. Its owner sees them and accepts or declines.
    func flyyDrop(_ urls: [URL], to id: String, owned: Bool = false) {
        guard let device = registry[id] else { return }

        let share = share
        let plugin = flyyDropPlugin
        DispatchQueue.global(qos: .userInitiated).async {
            let staged = urls.compactMap { try? Self.stage($0, with: share, move: owned) }
            plugin.send(staged, to: device)
        }
    }

    /// FlyyDrops a link or some text.
    func flyyDrop(text: String, to id: String) {
        guard let device = registry[id] else { return }

        let plugin = flyyDropPlugin
        DispatchQueue.global(qos: .userInitiated).async { plugin.send([], text: text, to: device) }
    }

    func cancelFlyyDrop(to deviceId: String) {
        guard let send = flyyDropSends[deviceId] else { return }

        flyyDropPlugin.cancel(send.id, to: deviceId)
        flyyDropSends[deviceId] = nil
    }

    func acceptFlyyDrop(_ id: String) { flyyDropPlugin.accept(id) }

    func declineFlyyDrop(_ id: String) { flyyDropPlugin.decline(id) }

    private func restoreFlyyDrop() {
        let defaults = UserDefaults.standard
        let mode = defaults.string(forKey: "flyyDropReceiving").flatMap(FlyyDrop.Receiving.init(rawValue:)) ?? .off
        flyyDropPlugin.drop.restore(mode, until: (defaults.object(forKey: "flyyDropUntil") as? NSNumber)?.int64Value)
        publishFlyyDropReceiving()

        let notifier = notifier
        flyyDropPlugin.onAsk = { [weak self] ask in
            notifier.ask(ask)
            Task { @MainActor in self?.flyyDropAsks.append(ask) }
        }
        flyyDropPlugin.onAskEnded = { [weak self] id in
            notifier.withdrawAsk(id)
            Task { @MainActor in self?.flyyDropAsks.removeAll { $0.id == id } }
        }
        flyyDropPlugin.onSend = { [weak self] deviceId, send in
            Task { @MainActor in
                guard let self else { return }
                guard send.stage == .waiting || self.flyyDropSends[deviceId]?.id == send.id else { return }

                self.flyyDropSends[deviceId] = send
                if send.isFinished { self.forgetFlyyDrop(send, to: deviceId) }
            }
        }
        flyyDropPlugin.onActivity = { [weak self] activity in Task { @MainActor in self?.record(activity) } }
    }

    /// Clears a finished FlyyDrop from its row after a few seconds.
    private func forgetFlyyDrop(_ send: FlyyDropSend, to deviceId: String) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if flyyDropSends[deviceId]?.id == send.id { flyyDropSends[deviceId] = nil }
        }
    }

    private func publishFlyyDropReceiving() {
        flyyDropReceiving = flyyDropPlugin.drop.receiving
        flyyDropUntil = flyyDropPlugin.drop.receivingUntil.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    // MARK: Lifecycle

    /// The app came to the front: find and connect to devices.
    func becameActive() {
        waiting?.cancel()
        waiting = nil
        endBackgroundTask()
        running = true
        engine.start()
        playOnTv.startSearching()
    }

    /// The app left the front. iOS soon freezes it, so finish moving files first, then close every link.
    func enteredBackground() {
        guard running else { return }

        guard share.isBusy else {
            stopLinks()
            return
        }

        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish transfers") { [weak self] in
                self?.waiting?.cancel()
                self?.waiting = nil
                self?.stopLinks()
            }
        }
        guard backgroundTask != .invalid else {
            stopLinks()
            return
        }

        waiting?.cancel()
        waiting = Task { @MainActor in
            while share.isBusy, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if !Task.isCancelled { stopLinks() }
        }
    }

    private func stopLinks() {
        running = false
        engine.stop()
        playOnTv.stopSearching()
        playOnTv.stop()
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }

        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Updates

    private func wire() {
        engine.onChange = { [weak self] in Task { @MainActor in self?.publish() } }
        engine.onBlockedChange = { [weak self] blocked in Task { @MainActor in self?.localNetworkBlocked = blocked } }
        engine.onError = { [weak self] message in Task { @MainActor in self?.error = message } }
        let flyyDropPlugin = flyyDropPlugin
        engine.onTick = { [weak self] in
            flyyDropPlugin.tick()
            Task { @MainActor in
                guard let self, self.flyyDropPlugin.drop.receiving != self.flyyDropReceiving else { return }

                self.publishFlyyDropReceiving()
            }
        }

        battery.onChange = { [weak self] in Task { @MainActor in self?.publish() } }
        share.onActivity = { [weak self] activity in Task { @MainActor in self?.record(activity) } }

        let notifier = notifier
        share.onReceived = { activity in
            Task { @MainActor in
                if UIApplication.shared.applicationState != .active { notifier.received(activity) }
            }
        }
        notifier.onOpen = { [weak self] url in Task { @MainActor in self?.open(url) } }
        notifier.askPermission()
    }

    /// Opens a received file in the viewer, or a link in the browser.
    func open(_ url: URL) {
        if url.isFileURL {
            opening = url
        } else {
            UIApplication.shared.open(url)
        }
    }

    private func record(_ activity: Activity) {
        if let index = recent.firstIndex(where: { $0.id == activity.id }) {
            recent[index] = activity
            return
        }

        recent.insert(activity, at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
    }

    private func publish() {
        known = engine.known.all
        devices = registry.all
            .map { device in
                let state = device.pairState
                let showsCode = state == .requested || state == .requestedByPeer
                let identity = device.link.identity

                return DeviceState(
                    id: device.id,
                    name: device.name,
                    type: identity.deviceType,
                    pairState: state,
                    code: showsCode ? device.verificationCode : nil,
                    battery: battery.status(for: device.id),
                    canFlyyDrop: identity.incomingCapabilities.contains(PacketType.flyyDropRequest),
                    canPair: device.canPair,
                    features: device.features
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
