import FlyyLinkKit
import SwiftUI

/// The share sheet's FlyyLink card: what is being sent, the devices to send it to, then how it went.
struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 16) {
                header
                content
            }
            .padding(20)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
            .padding(12)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.stage)
    }

    private var header: some View {
        HStack(spacing: 10) {
            FlyyLinkMark()
                .fill(FlyyLinkMark.gradient)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Send with FlyyLink").font(.headline)
                if !model.items.summary.isEmpty {
                    Text(model.items.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button {
                model.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .secondarySystemFill), in: Circle())
            }
            .accessibilityLabel("Cancel")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .loading:
            ProgressView().padding(.vertical, 24)
        case .choosing:
            targets
        case .connecting(let name):
            status(icon: nil, title: "Connecting to \(name)…", detail: nil)
        case .asking(let name):
            VStack(spacing: 12) {
                status(icon: nil, title: "Waiting for \(name) to accept…", detail: nil)
                Button("Stop asking") { model.stopAsking() }
                    .font(.subheadline.weight(.semibold))
            }
        case .sending(let name, let progress):
            VStack(spacing: 10) {
                status(icon: nil, title: "Sending to \(name)", detail: progress.map(Bytes.progress))
                if let progress {
                    ProgressView(value: progress.fraction).tint(Theme.accent)
                }
            }
        case .sent(let name):
            status(icon: "checkmark.circle.fill", title: "Sent to \(name)", detail: nil)
        case .failed(let message):
            VStack(spacing: 12) {
                status(icon: "exclamationmark.triangle.fill", title: message, detail: nil)
                if !model.items.isEmpty {
                    Button("Choose another device") { model.chooseAgain() }
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder private var targets: some View {
        if model.targets.isEmpty && model.nearby.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("Looking for devices nearby…").font(.headline)
                Text("Open FlyyLink on the other device and keep it on the same Wi-Fi.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.targets) { target in
                    row(target, detail: target.isConnected ? "Tap to send" : "Tap to connect and send", isOn: target.isConnected) {
                        model.send(to: target)
                    }
                }

                if !model.nearby.isEmpty {
                    Text("Nearby")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, model.targets.isEmpty ? 0 : 6)
                        .padding(.leading, 4)
                    ForEach(model.nearby) { target in
                        row(target, detail: "They'll be asked to accept", isOn: true) {
                            model.flyyDrop(to: target)
                        }
                    }
                }
            }
        }
    }

    private func row(_ target: ShareModel.Target, detail: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: target.type.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.onTint)
                    .frame(width: 44, height: 44)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Circle()
                    .fill(isOn ? Theme.ok : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func status(icon: String?, title: String, detail: String?) -> some View {
        VStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 40))
                    .foregroundStyle(icon.hasPrefix("checkmark") ? Theme.ok : Theme.warn)
                    .symbolEffect(.bounce, value: icon)
            } else {
                ProgressView()
            }
            Text(title).font(.headline).multilineTextAlignment(.center)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}
