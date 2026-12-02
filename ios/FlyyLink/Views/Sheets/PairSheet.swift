import FlyyLinkKit
import SwiftUI

/// Asks to pair with a device, showing the code both screens show so the user can check they match.
struct PairSheet: View {
    let device: DeviceState

    @EnvironmentObject private var model: AppModel

    private var theyAsked: Bool { device.pairState == .requestedByPeer }

    var body: some View {
        VStack(spacing: 18) {
            DeviceArt(type: device.type, width: 110)
                .padding(.top, 28)

            VStack(spacing: 6) {
                Text("Pair with \(device.name)?")
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                Text(theyAsked ? "Do you see the same code on both screens?" : "If the code matches, accept on \(device.name) too.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
            }

            if let code = device.code {
                Text(spaced(code))
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .foregroundStyle(Theme.onTint)
                    .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            }

            Spacer(minLength: 0)

            if theyAsked {
                HStack(spacing: 12) {
                    Button { model.reject(device.id) } label: {
                        Text("Decline").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)

                    Button { model.accept(device.id) } label: {
                        Text("Pair").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .font(.headline)
            } else {
                Button { model.unpair(device.id) } label: {
                    Text("Cancel").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .font(.headline)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
    }

    /// "AB12 CD34" reads easier than "AB12CD34".
    private func spaced(_ code: String) -> String {
        guard code.count == 8 else { return code }

        return "\(code.prefix(4)) \(code.suffix(4))"
    }
}
