import FlyyLinkKit
import SwiftUI
import UIKit

enum ComputerRemoteMode: String, CaseIterable {
    case touchpad, keyboard, slides

    var label: String {
        switch self {
        case .touchpad: return String(localized: "Touchpad")
        case .keyboard: return String(localized: "Keyboard")
        case .slides: return String(localized: "Slides")
        }
    }
}

/// The phone as a computer's touchpad, keyboard and slide clicker, with its volume and what it plays.
struct ComputerRemoteView: View {
    let device: Device
    let connected: Bool
    @ObservedObject var answers: ComputerRemotePlugin
    @ObservedObject var media: RemoteMediaPlugin
    let onClose: () -> Void

    @SceneStorage("computerRemoteMode") private var mode = ComputerRemoteMode.touchpad
    @State private var fullScreen = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var remote: ComputerRemote

    init(device: Device, connected: Bool, answers: ComputerRemotePlugin, media: RemoteMediaPlugin, onClose: @escaping () -> Void) {
        self.device = device
        self.connected = connected
        self.answers = answers
        self.media = media
        self.onClose = onClose
        _remote = State(initialValue: ComputerRemote(device: device))
    }

    private var answer: ComputerRemotePlugin.Answer? { answers.answers[device.id] }

    var body: some View {
        VStack(spacing: 18) {
            RemoteHeader(name: device.name, connected: connected, onClose: onClose)

            if answer?.ready == false {
                BlockedCard(isMac: answer?.isMac ?? false)
            }

            if let player = media.playing[device.id] {
                NowPlayingCard(player: player, artwork: player.albumArtUrl.flatMap { media.artwork[$0] }) { action in
                    media.press(action, on: device)
                }
            }

            ModeSwitch(modes: ComputerRemoteMode.allCases.map { ($0, $0.label) }, selection: $mode)

            switch mode {
            case .touchpad:
                PointerPad(remote: remote, onFullScreen: { fullScreen = true })
                MediaKeys(remote: remote)
            case .keyboard:
                ComputerKeyboard(remote: remote, isMac: answer?.isMac ?? false)
                PointerPad(remote: remote, onFullScreen: nil)
            case .slides:
                SlideControls(remote: remote)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, 8)
        .background(Theme.background.ignoresSafeArea())
        .fullScreenCover(isPresented: $fullScreen) {
            FullScreenTouchpad(remote: remote) { fullScreen = false }
        }
        .onAppear(perform: begin)
        .onDisappear(perform: remote.release)
        .onChange(of: connected) { _, now in
            if now { begin() }
        }
        .onChange(of: answer?.platform) { _, _ in
            remote.isMac = answer?.isMac ?? false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                begin()
            } else if phase == .background {
                remote.release()
            }
        }
    }

    private func begin() {
        remote.isMac = answer?.isMac ?? false
        remote.begin()
    }
}

/// What to turn on at the computer before it takes the phone's input.
private struct BlockedCard: View {
    let isMac: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.goldDeep)
                .frame(width: 40, height: 40)
                .background(Theme.gold.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text(isMac
                 ? LocalizedStringKey("On your Mac, allow FlyyLink in Accessibility settings, then turn on Let my devices control this Mac.")
                 : LocalizedStringKey("On your PC, turn on Let my devices control this PC in FlyyLink."))
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

/// Turns touchpad gestures into the computer's pointer, clicks, scrolls and drags.
final class ComputerTouchpad: TouchpadHandler {
    private let remote: ComputerRemote

    init(remote: ComputerRemote) {
        self.remote = remote
    }

    func touchpadMoved(dx: Double, dy: Double, elapsed: TimeInterval) {
        let gain = Self.gain(dx: dx, dy: dy, elapsed: elapsed)
        remote.move(dx: dx * gain, dy: dy * gain)
    }

    func touchpadScrolled(dx: Double, dy: Double) {
        remote.scroll(dx: -dx * 2, dy: dy * 2)
    }

    func touchpadTapped(fingers: Int) {
        remote.click(fingers > 1 ? .right : .left)
    }

    func touchpadHold(_ down: Bool) {
        remote.button(.left, down: down)
    }

    /// Speeds up quick slides so the pointer crosses a big screen in one swipe, and keeps slow ones precise.
    private static func gain(dx: Double, dy: Double, elapsed: TimeInterval) -> Double {
        let speed = hypot(dx, dy) / max(elapsed * 1000, 1)

        return 1.2 + min(speed, 2.0) * 1.4
    }
}

/// The touchpad with click and right-click bars along the bottom, which can be held while another finger moves.
private struct PointerPad: View {
    let remote: ComputerRemote
    let onFullScreen: (() -> Void)?

    @State private var handler: ComputerTouchpad?
    @State private var dragging = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous)

        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                TouchpadHint(text: "Use two fingers to scroll, or hold to drag.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)

                if let handler {
                    TouchpadSurface(handler: handler, pace: .computer) { dragging = $0 }
                }

                if let onFullScreen {
                    CornerButton(icon: "arrow.up.left.and.arrow.down.right", label: "Full screen", action: onFullScreen)
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack(spacing: 0) {
                MouseButtonBar(remote: remote, button: .left, label: "Click")
                Divider()
                MouseButtonBar(remote: remote, button: .right, label: "Right-click")
            }
            .frame(height: 56)
        }
        .background(Theme.surface, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(dragging ? Theme.cyan : Color.primary.opacity(0.08), lineWidth: dragging ? 2 : 1))
        .animation(.easeOut(duration: 0.15), value: dragging)
        .onAppear { handler = handler ?? ComputerTouchpad(remote: remote) }
    }
}

/// The whole screen as a touchpad, to use without looking. The hint fades after a moment.
struct FullScreenTouchpad: View {
    let remote: ComputerRemote
    let onExit: () -> Void

    @State private var handler: ComputerTouchpad?
    @State private var dragging = false
    @State private var hinting = true

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.background.ignoresSafeArea()

            TouchpadHint(text: "Tap to click, or tap with two fingers to right-click.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(hinting ? 1 : 0)
                .animation(.easeOut(duration: 0.6), value: hinting)
                .allowsHitTesting(false)

            if let handler {
                TouchpadSurface(handler: handler, pace: .computer) { dragging = $0 }
                    .ignoresSafeArea()
            }

            CornerButton(icon: "arrow.down.right.and.arrow.up.left", label: "Exit full screen", action: onExit)
                .padding(8)
        }
        .overlay {
            Rectangle()
                .strokeBorder(dragging ? Theme.cyan : .clear, lineWidth: 3)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .onAppear {
            handler = handler ?? ComputerTouchpad(remote: remote)
            remote.begin()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task {
            try? await Task.sleep(for: .seconds(2.5))
            hinting = false
        }
    }
}

private struct TouchpadHint: View {
    let text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "cursorarrow.motionlines")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Color.secondary.opacity(0.6))
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }
}

/// A small, quiet icon button tucked into a corner of the touchpad.
private struct CornerButton: View {
    let icon: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(4)
        .accessibilityLabel(Text(label))
    }
}

/// One half of the touchpad's button bar: held down while pressed, and let go if the press is interrupted.
private struct MouseButtonBar: View {
    let remote: ComputerRemote
    let button: RemoteInput.MouseButton
    let label: LocalizedStringKey

    @GestureState private var pressing = false
    @State private var down = false

    var body: some View {
        Rectangle()
            .fill(down ? Theme.tint : Color.clear)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
            .onChange(of: pressing) { _, now in hold(now) }
            .onDisappear { hold(false) }
            .accessibilityElement()
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { remote.click(button) }
    }

    private func hold(_ now: Bool) {
        guard now != down else { return }

        down = now
        if now { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        remote.button(button, down: now)
    }
}

/// Volume, and the previous, play and next keys, which work in any app playing on the computer.
private struct MediaKeys: View {
    let remote: ComputerRemote

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VolumeBar(
                onDown: { remote.press(ComputerRemote.volumeDown) },
                onMute: { remote.press(ComputerRemote.mute) },
                onUp: { remote.press(ComputerRemote.volumeUp) }
            )
            RoundKey(icon: "backward.fill", label: String(localized: "Previous")) { remote.press(ComputerRemote.previousTrack) }
            RoundKey(icon: "playpause.fill", label: String(localized: "Play"), solid: true) { remote.press(ComputerRemote.playPause) }
            RoundKey(icon: "forward.fill", label: String(localized: "Next")) { remote.press(ComputerRemote.nextTrack) }
        }
    }
}

/// A field that types on the computer, the keys a phone keyboard lacks, and modifiers that stay held for the next key,
/// so Ctrl then C copies. Labels follow the computer: Command and Option on a Mac, Ctrl and Win on a PC.
private struct ComputerKeyboard: View {
    let remote: ComputerRemote
    let isMac: Bool

    @State private var held: [String] = []

    private var modifiers: [(code: String, label: String)] {
        isMac
            ? [(ComputerRemote.meta, "⌘"), (ComputerRemote.alt, "⌥"), (ComputerRemote.shift, "⇧"), (ComputerRemote.control, "⌃")]
            : [(ComputerRemote.control, "Ctrl"), (ComputerRemote.alt, "Alt"), (ComputerRemote.shift, "Shift"), (ComputerRemote.meta, "Win")]
    }

    var body: some View {
        VStack(spacing: 10) {
            LiveTypeField(
                placeholder: String(localized: "Type on computer"),
                onText: remote.type,
                onDelete: { remote.press("Backspace") },
                onEnter: { press("Enter") },
                intercept: shortcut
            )
            .frame(height: 52)

            HStack(spacing: 8) {
                ForEach(modifiers, id: \.code) { modifier in
                    let on = held.contains(modifier.code)

                    KeyCap(on: on, label: modifier.label) {
                        if on {
                            held.removeAll { $0 == modifier.code }
                        } else {
                            held.append(modifier.code)
                        }
                    } content: {
                        Text(modifier.label).font(.subheadline.weight(.semibold))
                    }
                }
            }

            HStack(spacing: 8) {
                textKey("Esc", code: "Escape")
                textKey("Tab", code: "Tab")
                iconKey("chevron.left", label: "Left", code: "ArrowLeft")
                iconKey("chevron.up", label: "Up", code: "ArrowUp")
                iconKey("chevron.down", label: "Down", code: "ArrowDown")
                iconKey("chevron.right", label: "Right", code: "ArrowRight")
                iconKey("delete.left", label: "Backspace", code: "Backspace")
            }
        }
    }

    private func textKey(_ label: String, code: String) -> some View {
        KeyCap(label: label, repeats: true) { press(code) } content: {
            Text(label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func iconKey(_ icon: String, label: String, code: String) -> some View {
        KeyCap(label: String(localized: String.LocalizationValue(label)), repeats: true) { press(code) } content: {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold))
        }
    }

    private func press(_ code: String) {
        remote.press(code, modifiers: held)
        held.removeAll()
    }

    /// Sends typed letters as shortcuts while a modifier is held.
    private func shortcut(_ added: String) -> Bool {
        guard !held.isEmpty else { return false }

        added.forEach { remote.press($0, modifiers: held) }
        held.removeAll()
        return true
    }
}

/// A raised key. Modifiers light up while they are held for the next key; others can repeat while held.
private struct KeyCap<Content: View>: View {
    var on = false
    let label: String
    var repeats = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var down = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let cap = content()
            .foregroundStyle(on ? Theme.onTint : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(on ? Theme.tint : Theme.surface, in: shape)
            .overlay(shape.strokeBorder(on ? Theme.cyan : Color.primary.opacity(0.08)))
            .scaleEffect(down ? 0.94 : 1)
            .animation(.snappy(duration: 0.12), value: down)

        Group {
            if repeats {
                cap.repeatingPress(isDown: $down, action: action)
            } else {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    action()
                } label: {
                    cap
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// A big Next, a smaller Back, and keys to start, black out and end the show.
private struct SlideControls: View {
    let remote: ComputerRemote

    var body: some View {
        VStack(spacing: 16) {
            GeometryReader { space in
                let back = (space.size.width - 12) / 3

                HStack(spacing: 12) {
                    SlideKey(icon: "chevron.left", label: "Back", gold: false, action: remote.previousSlide)
                        .frame(width: back)
                    SlideKey(icon: "chevron.right", label: "Next", gold: true, action: remote.nextSlide)
                }
            }

            HStack(spacing: 28) {
                RoundKey(icon: "play.rectangle.fill", label: String(localized: "Start"), action: remote.startSlides)
                RoundKey(icon: "rectangle.slash", label: String(localized: "Black"), action: remote.blackScreen)
                RoundKey(icon: "xmark", label: String(localized: "End"), action: remote.endSlides)
            }
        }
    }
}

private struct SlideKey: View {
    let icon: String
    let label: LocalizedStringKey
    let gold: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)

        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: gold ? 52 : 38, weight: .semibold))
                Text(label).font(.headline)
            }
            .foregroundStyle(gold ? Theme.onHero : Color.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if gold {
                    shape.fill(Theme.hero)
                } else {
                    shape.fill(Theme.surface).overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PressScale())
    }
}
