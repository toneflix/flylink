import Combine
import FlyyLinkKit
import Foundation

/// Each computer's answer to `ComputerRemote.begin()`: its platform, and whether it plays our input yet.
/// Also declares the remote packets this phone sends to computers and TVs.
final class ComputerRemotePlugin: PhonePlugin, ObservableObject {
    let incoming: Set<String> = [PacketType.input]
    let outgoing: Set<String> = [PacketType.input, PacketType.remote]

    @Published private(set) var answers: [String: Answer] = [:]

    struct Answer: Equatable {
        var platform: String
        var ready: Bool

        var isMac: Bool { platform == RemoteInput.macOS }
    }

    func onPacket(_ packet: NetworkPacket, from device: Device) {
        guard case .begin(let platform, let ready) = RemoteInput(packet: packet) else { return }

        let deviceId = device.id
        DispatchQueue.main.async { self.answers[deviceId] = Answer(platform: platform, ready: ready) }
    }

    /// Whether the device is a computer that takes this phone's touchpad and keyboard.
    static func canControl(_ device: Device) -> Bool {
        let identity = device.link.identity

        return device.isPaired && identity.deviceType.isComputer && identity.incomingCapabilities.contains(PacketType.input)
    }
}

/// Works one computer's pointer and keyboard from this phone ("flyylink.input"). Mirrors ComputerRemote.kt.
final class ComputerRemote {
    static let control = "ControlLeft"
    static let alt = "AltLeft"
    static let shift = "ShiftLeft"
    static let meta = "MetaLeft"

    static let volumeUp = "AudioVolumeUp"
    static let volumeDown = "AudioVolumeDown"
    static let mute = "AudioVolumeMute"
    static let playPause = "MediaPlayPause"
    static let nextTrack = "MediaTrackNext"
    static let previousTrack = "MediaTrackPrevious"

    let device: Device

    /// Set from the computer's answer to `begin()`; picks the slide show shortcut.
    var isMac = false

    init(device: Device) {
        self.device = device
    }

    func begin() {
        send(.begin(platform: RemoteInput.iOS, ready: true))
    }

    /// Lets go of anything still held, and hands the computer back.
    func release() {
        send(.release)
    }

    func move(dx: Double, dy: Double) {
        send(.move(dx: dx, dy: dy))
    }

    func scroll(dx: Double, dy: Double) {
        send(.scroll(dx: dx, dy: dy))
    }

    func button(_ button: RemoteInput.MouseButton, down: Bool) {
        send(.button(button, down: down))
    }

    func click(_ button: RemoteInput.MouseButton = .left) {
        self.button(button, down: true)
        self.button(button, down: false)
    }

    /// Types text in pieces the computer accepts.
    func type(_ text: String) {
        var piece = ""

        for character in text {
            if piece.utf16.count + String(character).utf16.count > RemoteInput.maxText {
                send(.text(piece))
                piece = ""
            }
            piece.append(character)
        }

        if !piece.isEmpty { send(.text(piece)) }
    }

    /// Presses `code` while holding `modifiers`, such as "MetaLeft" and "KeyC" for Command-C.
    func press(_ code: String, modifiers: [String] = []) {
        modifiers.forEach { send(.key(code: $0, down: true)) }
        send(.key(code: code, down: true))
        send(.key(code: code, down: false))
        modifiers.reversed().forEach { send(.key(code: $0, down: false)) }
    }

    /// Presses `character` as a key, for shortcuts; false when it has no key of its own.
    @discardableResult
    func press(_ character: Character, modifiers: [String]) -> Bool {
        guard let key = KeyOf.character(character) else { return false }

        var held = modifiers
        if key.shifted, !held.contains(Self.shift) { held.append(Self.shift) }

        press(key.code, modifiers: held)
        return true
    }

    func nextSlide() {
        press("ArrowRight")
    }

    func previousSlide() {
        press("ArrowLeft")
    }

    /// Starts the show: Keynote's Option-Command-P on a Mac, PowerPoint's F5 on a PC.
    func startSlides() {
        if isMac {
            press("KeyP", modifiers: [Self.meta, Self.alt])
        } else {
            press("F5")
        }
    }

    func blackScreen() {
        press("KeyB")
    }

    func endSlides() {
        press("Escape")
    }

    private func send(_ input: RemoteInput) {
        device.send(input.toPacket())
    }

    /// The US keyboard key that types a character, and whether it needs Shift.
    private enum KeyOf {
        private static let plain: [Character: String] = [
            " ": "Space", "-": "Minus", "=": "Equal", "[": "BracketLeft", "]": "BracketRight", "\\": "Backslash",
            ";": "Semicolon", "'": "Quote", "`": "Backquote", ",": "Comma", ".": "Period", "/": "Slash",
            "\n": "Enter", "\t": "Tab",
        ]
        private static let shifted: [Character: String] = [
            "!": "Digit1", "@": "Digit2", "#": "Digit3", "$": "Digit4", "%": "Digit5", "^": "Digit6", "&": "Digit7",
            "*": "Digit8", "(": "Digit9", ")": "Digit0", "_": "Minus", "+": "Equal", "{": "BracketLeft",
            "}": "BracketRight", "|": "Backslash", ":": "Semicolon", "\"": "Quote", "~": "Backquote", "<": "Comma",
            ">": "Period", "?": "Slash",
        ]

        static func character(_ character: Character) -> (code: String, shifted: Bool)? {
            guard character.isASCII else { return nil }

            if character.isLetter { return ("Key\(character.uppercased())", character.isUppercase) }
            if character.isNumber { return ("Digit\(character)", false) }
            if let code = plain[character] { return (code, false) }
            if let code = shifted[character] { return (code, true) }

            return nil
        }
    }
}
