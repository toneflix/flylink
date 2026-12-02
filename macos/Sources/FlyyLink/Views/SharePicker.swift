import AppKit
import Combine
import SwiftUI
import FlyyLinkKit

/// The window a share opens when no paired device is connected: the devices nearby to send it to, and how it goes.
@MainActor
final class SharePicker: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var request = ShareRequest()
    /// The device it went to, once one was picked.
    @Published private(set) var sentTo: String?

    private weak var model: AppModel?
    private unowned let inbox: ShareInbox
    private var window: NSWindow?
    private var watching: Set<AnyCancellable> = []
    private var shown = 0
    private var shownAt = Date()
    private var isDone = false
    /// A FlyyDrop went out and its owner hasn't answered yet.
    private var isAsking = false

    /// How long a paired device that connects still gets the share on its own, as it did before the picker.
    private static let autoSendWindow: TimeInterval = 10

    init(model: AppModel, inbox: ShareInbox) {
        self.model = model
        self.inbox = inbox
    }

    func show(_ request: ShareRequest) {
        guard let model else { return }

        stopAsking()
        self.request = request
        sentTo = nil
        isDone = false
        shown += 1
        shownAt = Date()
        watching = [
            model.$flyyDropSends.sink { [weak self] sends in self?.followFlyyDrop(sends) },
            model.$primaryId.sink { [weak self] id in self?.pairedConnected(id) },
        ]

        let window = window ?? makeWindow()
        let hosting = NSHostingView(rootView: SharePickerView(picker: self, model: model))
        hosting.sizingOptions = [.intrinsicContentSize]
        window.contentView = hosting
        window.center()

        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Paired devices that are connected, then devices nearby that take FlyyDrops.
    func targets(in devices: [DeviceState]) -> [DeviceState] {
        let paired = devices.filter { $0.pairState == .paired }
        let nearby = devices.filter { $0.pairState == .notPaired && $0.canFlyyDrop }

        return paired + nearby
    }

    /// Sends to the device picked. One request at a time; a declined FlyyDrop leaves the others to try.
    func pick(_ device: DeviceState) {
        guard !isDone, !isAsking else { return }

        sentTo = device.id
        isAsking = device.pairState != .paired
        inbox.send(request, to: device)

        if device.pairState == .paired { closeSoon() }
    }

    func cancel() {
        window?.close()
    }

    /// A paired device that connects soon after the share opened takes it, as if it had been there all along.
    private func pairedConnected(_ id: String?) {
        guard let id, sentTo == nil, Date().timeIntervalSince(shownAt) < Self.autoSendWindow,
              let device = model?.devices.first(where: { $0.id == id })
        else { return }

        pick(device)
    }

    /// Closes once the FlyyDrop went through. A decline leaves the window up to try another device.
    private func followFlyyDrop(_ sends: [String: FlyyDropSend]) {
        guard isAsking, let id = sentTo, let send = sends[id], send.isFinished else { return }

        isAsking = false
        if send.stage == .sent { closeSoon() }
    }

    private func stopAsking() {
        if isAsking, let id = sentTo { model?.cancelFlyyDrop(to: id) }

        isAsking = false
    }

    private func closeSoon() {
        isDone = true
        let showing = shown
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if shown == showing { window?.close() }
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 320),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Send with FlyyLink"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.delegate = self

        return window
    }

    func windowWillClose(_ notification: Notification) {
        stopAsking()
        watching = []
        sentTo = nil
    }
}

/// What is being shared, and a row for each device it can go to.
struct SharePickerView: View {
    @ObservedObject var picker: SharePicker
    @ObservedObject var model: AppModel

    var body: some View {
        let targets = picker.targets(in: model.devices)

        VStack(alignment: .leading, spacing: 16) {
            summary

            if targets.isEmpty {
                searching
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Send to")
                    ForEach(targets) { device in
                        SharePickerRow(device: device, picker: picker, model: model)
                    }
                }
            }

            Button("Cancel") { picker.cancel() }
                .buttonStyle(PillStyle(prominent: false))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(width: 340)
        .glassBackdrop()
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: targets.map(\.id))
    }

    private var summary: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.tint)
                .frame(width: 40, height: 40)
                .overlay(
                    Image(lucide: icon, size: 16, weight: .semibold)
                        .foregroundStyle(Theme.accent)
                )

            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 0)
        }
    }

    private var searching: some View {
        VStack(spacing: 10) {
            RadarRings(size: 96) {
                Image(lucide: .radar, size: 18, weight: .semibold).foregroundStyle(Theme.accent)
            }
            Text("Looking for devices nearby…")
                .font(.system(size: 13, weight: .semibold))
            Text("Open FlyyLink on the other device and keep it on the same Wi-Fi.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var files: [URL] { picker.request.files }

    private var icon: Lucide {
        guard !files.isEmpty else { return .link }

        return files.allSatisfy(\.isImage) ? .image : .fileText
    }

    private var title: String {
        if files.count == 1 { return files[0].lastPathComponent }
        if files.count > 1 { return "\(files.count) \(files.allSatisfy(\.isImage) ? "photos" : "files")" }

        return picker.request.text?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

/// One device in the picker: tap to send, then how it is going.
private struct SharePickerRow: View {
    let device: DeviceState
    @ObservedObject var picker: SharePicker
    @ObservedObject var model: AppModel

    private var flyyDrop: FlyyDropSend? { picker.sentTo == device.id ? model.flyyDropSends[device.id] : nil }

    private var isPaired: Bool { device.pairState == .paired }

    var body: some View {
        Button { picker.pick(device) } label: {
            HStack(spacing: 12) {
                Group {
                    if flyyDrop?.stage == .waiting {
                        RadarRings(size: 36) { DeviceArt(type: device.type, width: 10, screen: Theme.screen) }
                    } else {
                        DeviceArt(type: device.type, width: 20, screen: Theme.screen)
                    }
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }

                Spacer(minLength: 0)

                trailing
            }
            .card(padding: 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: flyyDrop?.stage)
    }

    private var status: String {
        if let flyyDrop { return flyyDrop.status }
        if isPaired { return picker.sentTo == device.id ? "Sent" : "Paired" }

        return "They'll be asked to accept"
    }

    @ViewBuilder private var trailing: some View {
        switch flyyDrop?.stage {
        case .waiting:
            Button { model.cancelFlyyDrop(to: device.id) } label: {
                Image(lucide: .x, size: 12, weight: .semibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.thumb, in: Circle())
            }
            .buttonStyle(PressStyle())
            .help("Stop asking")
        case .sending:
            ProgressRing(fraction: flyyDrop?.progress?.fraction ?? 0)
        case .sent:
            Image(lucide: .circleCheck, size: 16, weight: .semibold).foregroundStyle(Theme.ok)
        case .declined, .noAnswer, .failed:
            Image(lucide: .circleX, size: 16, weight: .semibold).foregroundStyle(Theme.warn)
        case nil:
            if isPaired && picker.sentTo == device.id {
                Image(lucide: .circleCheck, size: 16, weight: .semibold).foregroundStyle(Theme.ok)
            } else {
                Image(lucide: isPaired ? .send : .radar, size: 14, weight: .semibold)
                    .foregroundStyle(Theme.accentStrong)
                    .frame(width: 30, height: 28)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

private extension URL {
    var isImage: Bool {
        ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif"].contains(pathExtension.lowercased())
    }
}
