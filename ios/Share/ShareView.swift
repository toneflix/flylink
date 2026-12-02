import FlyyLinkKit
import SwiftUI

/// The share sheet's FlyyLink card: what is being sent, the paired devices to send it to, then how it went.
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
            status(icon: "exclamationmark.triangle.fill", title: message, detail: nil)
        }
    }

    @ViewBuilder private var targets: some View {
        if model.targets.isEmpty {
            Text("Pair with a computer or TV in the FlyyLink app first, then it shows up here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.vertical, 16)
        } else {
            VStack(spacing: 8) {
                ForEach(model.targets) { target in
                    Button {
                        model.send(to: target)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: target.type.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Theme.onTint)
                                .frame(width: 44, height: 44)
                                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(target.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text(target.isConnected ? "Tap to send" : "Tap to connect and send")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Circle()
                                .fill(target.isConnected ? Theme.ok : Color.secondary.opacity(0.4))
                                .frame(width: 8, height: 8)
                        }
                        .padding(10)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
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
