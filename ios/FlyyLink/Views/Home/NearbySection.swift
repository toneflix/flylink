import FlyyLinkKit
import SwiftUI

/// Computers and TVs nearby that aren't paired yet. Tapping one asks it to pair.
struct NearbySection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Nearby")

            VStack(spacing: 0) {
                ForEach(Array(model.nearby.filter(\.canPair).enumerated()), id: \.element.id) { index, device in
                    if index > 0 { Divider().padding(.leading, 70) }
                    row(device)
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    private func row(_ device: DeviceState) -> some View {
        Button {
            model.requestPair(device.id)
        } label: {
            HStack(spacing: 14) {
                IconChip(icon: device.type.symbol, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(status(device)).font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                }
                Spacer()
                if device.pairState == .requested {
                    ProgressView()
                } else {
                    Text("Pair")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.onTint)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Theme.tint, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .buttonStyle(PressableStyle())
    }

    private func status(_ device: DeviceState) -> String {
        switch device.pairState {
        case .requested: return "Waiting for \(device.name)…"
        case .requestedByPeer: return "Wants to pair"
        case .paired, .notPaired: return device.type.label
        }
    }
}
