import FlyyLinkKit
import SwiftUI
import UIKit

/// A remote for a paired FlyyLink TV: what's playing, the arrows and OK or a touchpad, Back, Home, volume, and a field
/// that types on the TV.
struct TvRemoteView: View {
    let device: Device
    let connected: Bool
    @ObservedObject var media: RemoteMediaPlugin
    let onClose: () -> Void

    @SceneStorage("tvRemoteTouchpad") private var touchpad = false
    @State private var handler: TvTouchpad?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                RemoteHeader(name: device.name, connected: connected, onClose: onClose)

                if let player = media.playing[device.id] {
                    NowPlayingCard(player: player, artwork: player.albumArtUrl.flatMap { media.artwork[$0] }) { action in
                        media.press(action, on: device)
                    }
                }

                ModeSwitch(modes: [(false, String(localized: "Buttons")), (true, String(localized: "Touchpad"))], selection: $touchpad)

                if touchpad {
                    pad
                } else {
                    DPad(onKey: key)
                }

                HStack(spacing: 28) {
                    RoundKey(icon: "arrow.uturn.backward", label: String(localized: "Back")) { key(TvRemote.back) }
                    RoundKey(icon: "house.fill", label: String(localized: "Home")) { key(TvRemote.home) }
                    RoundKey(icon: "ellipsis", label: String(localized: "Options")) { key(TvRemote.menu) }
                }

                HStack(alignment: .top, spacing: 16) {
                    VolumeBar(onDown: { key(TvRemote.volumeDown) }, onMute: { key(TvRemote.mute) }, onUp: { key(TvRemote.volumeUp) })
                    RoundKey(icon: "playpause.fill", label: String(localized: "Play"), solid: true) { key(TvRemote.playPause) }
                }

                LiveTypeField(
                    placeholder: String(localized: "Type on TV"),
                    onText: { send(.text($0)) },
                    onDelete: { key(TvRemote.delete) },
                    onEnter: { key(TvRemote.enter) }
                )
                .frame(height: 52)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollDisabled(touchpad)
        .background(Theme.background.ignoresSafeArea())
        .onAppear { handler = handler ?? TvTouchpad(device: device) }
    }

    private var pad: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous)

        return ZStack {
            Text("Slide to move, tap to click and use two fingers to scroll.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(24)
                .allowsHitTesting(false)

            if let handler {
                TouchpadSurface(handler: handler, pace: .tv)
            }
        }
        .frame(height: 300)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
    }

    private func key(_ name: String) {
        send(.key(name))
    }

    private func send(_ press: TvRemote) {
        device.send(press.toPacket())
    }
}

/// Moves the TV's pointer from the touchpad; one tap clicks.
final class TvTouchpad: TouchpadHandler {
    private let device: Device

    init(device: Device) {
        self.device = device
    }

    func touchpadMoved(dx: Double, dy: Double, elapsed: TimeInterval) {
        device.send(TvRemote.move(dx: dx, dy: dy).toPacket())
    }

    func touchpadScrolled(dx: Double, dy: Double) {
        device.send(TvRemote.scroll(dx: dx, dy: dy).toPacket())
    }

    func touchpadTapped(fingers: Int) {
        guard fingers == 1 else { return }

        device.send(TvRemote.click.toPacket())
    }
}

/// The ring of arrows around a gold OK button. Every key repeats while held.
private struct DPad: View {
    let onKey: (String) -> Void
    var size: CGFloat = 270

    @State private var okDown = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.surface)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))

            VStack {
                ArrowKey(icon: "chevron.up", label: "Up") { onKey(TvRemote.up) }
                Spacer()
                ArrowKey(icon: "chevron.down", label: "Down") { onKey(TvRemote.down) }
            }
            HStack {
                ArrowKey(icon: "chevron.left", label: "Left") { onKey(TvRemote.left) }
                Spacer()
                ArrowKey(icon: "chevron.right", label: "Right") { onKey(TvRemote.right) }
            }

            Text("OK")
                .font(.title3.weight(.bold))
                .foregroundStyle(Theme.onHero)
                .frame(width: size * 0.38, height: size * 0.38)
                .background(Theme.hero, in: Circle())
                .shadow(color: Theme.goldDeep.opacity(0.35), radius: 10, y: 4)
                .scaleEffect(okDown ? 0.94 : 1)
                .animation(.snappy(duration: 0.12), value: okDown)
                .repeatingPress(isDown: $okDown) { onKey(TvRemote.select) }
                .clipShape(Circle())
                .accessibilityLabel("OK")
        }
        .frame(width: size, height: size)
    }
}

private struct ArrowKey: View {
    let icon: String
    let label: LocalizedStringKey
    let action: () -> Void

    @State private var down = false

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 30, weight: .semibold))
            .frame(width: 84, height: 84)
            .background(down ? Theme.tint : .clear, in: Circle())
            .repeatingPress(isDown: $down, action: action)
            .clipShape(Circle())
            .accessibilityLabel(Text(label))
    }
}
