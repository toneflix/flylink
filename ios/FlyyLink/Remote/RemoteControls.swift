import FlyyLinkKit
import SwiftUI
import UIKit

/// The close button, the device's name and whether it is connected.
struct RemoteHeader: View {
    let name: String
    let connected: Bool
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(connected ? Theme.ok : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(connected ? LocalizedStringKey("Connected") : LocalizedStringKey("Not connected"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

/// What the device is playing, on the gold hero card, with its controls.
struct NowPlayingCard: View {
    let player: MediaPlayer
    let artwork: URL?
    let onAction: (MediaAction) -> Void

    var body: some View {
        HStack(spacing: 12) {
            art

            VStack(alignment: .leading, spacing: 2) {
                Text(player.title.isEmpty ? (player.isPlaying ? "Playing" : "Paused") : player.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(player.artist.isEmpty ? player.name : player.artist)
                    .font(.footnote)
                    .opacity(0.75)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if player.canGoPrevious {
                control("backward.fill", label: "Previous") { onAction(.previous) }
            }
            control(player.isPlaying ? "pause.fill" : "play.fill", label: player.isPlaying ? "Pause" : "Play") { onAction(.playPause) }
            if player.canGoNext {
                control("forward.fill", label: "Next") { onAction(.next) }
            }
        }
        .foregroundStyle(Theme.onHero)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.hero, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private var art: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.12))

            if let artwork, let image = UIImage(contentsOfFile: artwork.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Image(systemName: "music.note").font(.system(size: 20, weight: .semibold))
            }
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }

    private func control(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Picks one of a remote's modes, such as the arrows or the touchpad.
struct ModeSwitch<Mode: Hashable>: View {
    let modes: [(mode: Mode, label: String)]
    @Binding var selection: Mode
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(modes, id: \.mode) { item in
                let selected = item.mode == selection

                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = item.mode }
                } label: {
                    Text(item.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Theme.onTint : Color.secondary)
                        .padding(.horizontal, modes.count > 2 ? 18 : 22)
                        .padding(.vertical, 10)
                        .background {
                            if selected {
                                Capsule().fill(Theme.tint).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A key that presses once on tap and keeps pressing while held, like a real remote. Stops when the press is
/// interrupted or the key goes away.
struct RepeatingPress: ViewModifier {
    let action: () -> Void
    @Binding var isDown: Bool
    @GestureState private var pressing = false
    @State private var repeater: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
            .onChange(of: pressing) { _, now in
                if now { start() } else { stop() }
            }
            .onDisappear(perform: stop)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func start() {
        guard repeater == nil else { return }

        isDown = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        action()
        repeater = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(110))
            }
        }
    }

    private func stop() {
        repeater?.cancel()
        repeater = nil
        isDown = false
    }
}

extension View {
    func repeatingPress(isDown: Binding<Bool> = .constant(false), action: @escaping () -> Void) -> some View {
        modifier(RepeatingPress(action: action, isDown: isDown))
    }
}

/// A round key with its name under it.
struct RoundKey: View {
    let icon: String
    let label: String
    var solid = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                action()
            } label: {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(solid ? Theme.onTint : Color.primary)
                    .frame(width: 62, height: 62)
                    .background(solid ? Theme.tint : Theme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(label)

            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// Volume down, mute and up in one pill. Down and up repeat while held.
struct VolumeBar: View {
    let onDown: () -> Void
    let onMute: () -> Void
    let onUp: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                segment("speaker.wave.1.fill", label: "Volume down", action: onDown)
                segment("speaker.slash.fill", label: "Mute", repeats: false, action: onMute)
                segment("speaker.wave.3.fill", label: "Volume up", action: onUp)
            }
            .background(Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))

            Text("Volume")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func segment(_ icon: String, label: String, repeats: Bool = true, action: @escaping () -> Void) -> some View {
        let glyph = Image(systemName: icon)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 58, height: 62)
            .contentShape(Rectangle())

        if repeats {
            glyph
                .repeatingPress(action: action)
                .accessibilityLabel(label)
        } else {
            Button(action: action) { glyph }
                .buttonStyle(PressScale())
                .accessibilityLabel(label)
        }
    }
}

/// Shrinks a little while pressed.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Typing here types on the other device as you go: new letters go out as `onText`, and each deleted one as
/// `onDelete`, even when the field is already empty. `intercept` may take new letters first, such as a shortcut
/// while a modifier is held, and then the field clears.
struct LiveTypeField: UIViewRepresentable {
    let placeholder: String
    let onText: (String) -> Void
    let onDelete: () -> Void
    let onEnter: () -> Void
    var intercept: (String) -> Bool = { _ in false }

    func makeUIView(context: Context) -> BackspaceField {
        let field = BackspaceField()
        field.placeholder = placeholder
        field.delegate = context.coordinator
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .go
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.borderStyle = .none
        field.leftView = Self.icon("keyboard")
        field.leftViewMode = .always
        field.rightView = Self.enterButton(context.coordinator)
        field.rightViewMode = .always
        field.backgroundColor = UIColor(Theme.surface)
        field.layer.cornerRadius = 20
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.separator.cgColor
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.heightAnchor.constraint(equalToConstant: 52).isActive = true
        let coordinator = context.coordinator
        coordinator.field = field
        field.onEmptyDelete = { coordinator.parent.onDelete() }
        return field
    }

    func updateUIView(_ field: BackspaceField, context: Context) {
        context.coordinator.parent = self
        field.placeholder = placeholder
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private static func icon(_ name: String) -> UIView {
        let image = UIImageView(image: UIImage(systemName: name))
        image.tintColor = .secondaryLabel
        image.contentMode = .center
        image.frame = CGRect(x: 0, y: 0, width: 48, height: 52)
        return image
    }

    private static func enterButton(_ coordinator: Coordinator) -> UIView {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "return"), for: .normal)
        button.tintColor = .label
        button.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        button.accessibilityLabel = String(localized: "Enter")
        button.addTarget(coordinator, action: #selector(Coordinator.enter), for: .touchUpInside)
        return button
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LiveTypeField
        weak var field: UITextField?

        init(_ parent: LiveTypeField) {
            self.parent = parent
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            if !string.isEmpty, parent.intercept(string) {
                textField.text = ""
                return false
            }

            let deleted = (textField.text as NSString?)?.substring(with: range).count ?? 0
            for _ in 0..<deleted { parent.onDelete() }
            if !string.isEmpty { parent.onText(string) }

            return true
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            enter()
            return false
        }

        @objc func enter() {
            parent.onEnter()
            field?.text = ""
        }
    }
}

/// A text field that reports Backspace even when it has nothing left to delete.
final class BackspaceField: UITextField {
    var onEmptyDelete: () -> Void = {}

    override func deleteBackward() {
        if text?.isEmpty ?? true { onEmptyDelete() }
        super.deleteBackward()
    }
}
