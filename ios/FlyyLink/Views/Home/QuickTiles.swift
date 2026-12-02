import FlyyLinkKit
import SwiftUI

/// What to do with the device the home screen shows.
struct QuickTiles: View {
    let device: DeviceState

    @EnvironmentObject private var model: AppModel
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var writesLink = false
    @State private var remoteId: String?
    @State private var playsOnTv = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: columns, spacing: 10) {
                if !device.isTv {
                    Tile(icon: "photo.on.rectangle", title: "Send photos") { picksPhotos = true }
                    Tile(icon: "doc.badge.arrow.up", title: "Send files") { picksFiles = true }
                    Tile(icon: "link", title: "Open link") { writesLink = true }
                }
                if hasRemote {
                    Tile(icon: device.isTv ? "appletvremote.gen4.fill" : "rectangle.and.hand.point.up.left.fill", title: "Remote") {
                        remoteId = device.id
                    }
                }
                PlayOnTvTile(model: model.playOnTv) { playsOnTv = true }
            }

            if device.isComputer {
                ClipboardCard(plugin: model.clipboard)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { remoteId != nil }, set: { if !$0 { remoteId = nil } })) {
            if let remoteId {
                RemoteScreen(deviceId: remoteId, name: device.name) { self.remoteId = nil }
            }
        }
        .sheet(isPresented: $playsOnTv) {
            PlayOnTvView(model: model.playOnTv) { playsOnTv = false }
        }
        .sendPickers(photos: $picksPhotos, files: $picksFiles) { urls, owned in
            model.sendFiles(urls, to: device.id, owned: owned)
        }
        .sheet(isPresented: $writesLink) {
            LinkSheet(deviceName: device.name) { text in model.sendText(text, to: device.id) }
                .presentationDetents([.height(260)])
        }
    }
}

extension QuickTiles {
    /// TVs running FlyyLink take the TV remote; computers the touchpad and keyboard.
    private var hasRemote: Bool {
        guard device.isPaired, let connected = model.device(device.id) else { return false }

        return device.isTv
            ? connected.link.identity.incomingCapabilities.contains(PacketType.remote)
            : ComputerRemotePlugin.canControl(connected)
    }
}

/// The remote that fits the device: a TV's or a computer's. Each new connection gets a fresh remote, and while the
/// device is away it waits with its name.
private struct RemoteScreen: View {
    let deviceId: String
    let name: String
    let onClose: () -> Void

    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isConnected(deviceId), let device = model.device(deviceId) {
            Group {
                if device.link.identity.deviceType == .tv {
                    TvRemoteView(device: device, connected: true, media: model.remoteMedia, onClose: onClose)
                } else {
                    ComputerRemoteView(device: device, connected: true, answers: model.remote, media: model.remoteMedia, onClose: onClose)
                }
            }
            .id(ObjectIdentifier(device))
        } else {
            VStack(spacing: 24) {
                RemoteHeader(name: name, connected: false, onClose: onClose)
                Spacer()
                ProgressView()
                Text("Waiting for \(name) to come back…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
        }
    }
}

/// Shown while a TV is around or playing.
private struct PlayOnTvTile: View {
    @ObservedObject var model: PlayOnTvModel
    let action: () -> Void

    var body: some View {
        if model.session != nil || !model.tvs.isEmpty {
            Tile(icon: model.session == nil ? "tv" : "tv.and.mediabox.fill", title: "Play on TV", action: action)
        }
    }
}

/// Types or pastes a link to open on the other device. Plain text lands on its clipboard instead.
struct LinkSheet: View {
    let deviceName: String
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Open on \(deviceName)").font(.title3.weight(.bold))

            HStack(spacing: 10) {
                TextField("Paste or type a link", text: $text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(14)
                    .background(Theme.surfaceVariant, in: RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first { text = first }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.roundedRectangle(radius: Theme.radiusSmall))
            }

            Button(action: send) {
                Text("Send").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(20)
        .onAppear { focused = true }
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        onSend(trimmed)
        dismiss()
    }
}
