import FlyyLinkKit
import Foundation

/// Text the user sends: a web link opens on the other device, anything else lands on its clipboard.
struct SharedText {
    let text: String

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        text = trimmed
    }

    /// The web link, when the text is one.
    var link: URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }

        return url
    }

    var packet: NetworkPacket {
        link == nil ? Share.textPacket(text) : Share.linkPacket(text)
    }

    /// The first line, short enough for a row.
    var preview: String {
        String((text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text).prefix(80))
    }
}
