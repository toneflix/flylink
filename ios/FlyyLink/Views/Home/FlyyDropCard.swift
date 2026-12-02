import FlyyLinkKit
import SwiftUI

/// FlyyDrop: send to nearby phones and computers without pairing, and choose who may send to this iPhone.
struct FlyyDropCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var target: DeviceState?
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var writesLink = false

    private var nearby: [DeviceState] { model.devices.filter { $0.canFlyyDrop && !$0.isPaired } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("FlyyDrop").font(.headline)
                    Text("Share with anyone nearby, no pairing needed")
                        .font(.footnote)
                        .foregroundStyle(Theme.onSurfaceVariant)
                }
                Spacer(minLength: 8)
                receivingMenu
            }

            if nearby.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title3)
                        .foregroundStyle(Theme.accent)
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                    Text("Phones and computers with FlyyLink open show up here.")
                        .font(.footnote)
                        .foregroundStyle(Theme.onSurfaceVariant)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(nearby) { device in
                    row(device)
                }
            }
        }
        .card()
        .sendPickers(photos: $picksPhotos, files: $picksFiles) { urls, owned in
            if let target { model.flyyDrop(urls, to: target.id, owned: owned) }
        }
        .sheet(isPresented: $writesLink) {
            if let target {
                LinkSheet(deviceName: target.name) { text in model.flyyDrop(text: text, to: target.id) }
                    .presentationDetents([.height(260)])
            }
        }
    }

    private var receivingMenu: some View {
        Menu {
            Picker("Who can FlyyDrop to you", selection: Binding(
                get: { model.flyyDropReceiving },
                set: { model.setFlyyDropReceiving($0) }
            )) {
                ForEach(FlyyDrop.Receiving.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(receivingLabel).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.onTint)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.tint, in: Capsule())
        }
        .accessibilityLabel("Who can FlyyDrop to you: \(receivingLabel)")
    }

    private var receivingLabel: String {
        guard model.flyyDropReceiving == .everyoneFor10Minutes, let until = model.flyyDropUntil else {
            return model.flyyDropReceiving.label
        }

        return "Everyone until \(until.formatted(date: .omitted, time: .shortened))"
    }

    private func row(_ device: DeviceState) -> some View {
        let send = model.flyyDropSends[device.id]

        return HStack(spacing: 12) {
            Image(systemName: device.type.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.onTint)
                .frame(width: 42, height: 42)
                .background(Theme.tint, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.subheadline.weight(.semibold))
                Text(send?.status ?? "Tap to FlyyDrop")
                    .font(.caption)
                    .foregroundStyle(send?.stage == .declined || send?.stage == .failed ? Theme.warn : Theme.onSurfaceVariant)
                if let progress = send?.progress, send?.stage == .sending {
                    ProgressView(value: progress.fraction).tint(Theme.accent)
                }
            }

            Spacer(minLength: 0)

            if let send, !send.isFinished {
                Button("Cancel") { model.cancelFlyyDrop(to: device.id) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
            } else {
                Menu {
                    Button { pick(device) { picksPhotos = true } } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                    Button { pick(device) { picksFiles = true } } label: { Label("Files", systemImage: "doc") }
                    Button { pick(device) { writesLink = true } } label: { Label("Link", systemImage: "link") }
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Theme.accent, in: Circle())
                }
                .accessibilityLabel("FlyyDrop to \(device.name)")
            }
        }
        .padding(.vertical, 2)
    }

    private func pick(_ device: DeviceState, then open: () -> Void) {
        target = device
        open()
    }
}

extension FlyyDrop.Receiving {
    var label: String {
        switch self {
        case .off: return "Paired only"
        case .everyoneFor10Minutes: return "Everyone for 10 minutes"
        case .everyone: return "Everyone"
        }
    }
}
