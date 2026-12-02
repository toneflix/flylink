import FlyyLinkKit
import SwiftUI

/// Someone nearby wants to FlyyDrop: who, what, and Accept or Decline.
struct FlyyDropAskSheet: View {
    let ask: FlyyDropAsk

    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: ask.isImages ? "photo.stack" : ask.offer.items.isEmpty ? "link" : "doc.on.doc")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.onHero)
                .frame(width: 72, height: 72)
                .background(Theme.hero, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.top, 28)

            VStack(spacing: 6) {
                Text("\(ask.deviceName) wants to FlyyDrop")
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                Text(ask.summary)
                    .font(.subheadline)
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                if !ask.isPaired {
                    Label("Not paired with you", systemImage: "person.badge.shield.checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.warn)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button { model.declineFlyyDrop(ask.id) } label: {
                    Text("Decline").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                Button { model.acceptFlyyDrop(ask.id) } label: {
                    Text("Accept").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.headline)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
    }
}
