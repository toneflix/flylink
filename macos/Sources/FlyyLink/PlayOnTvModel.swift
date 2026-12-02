import AppKit
import FlyyLinkKit

extension PlayOnTvModel {
    /// Asks for a photo, video or song, then lists TVs to play it on.
    func choose() {
        NSApplication.shared.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie, .audio]
        panel.prompt = "Choose"
        panel.message = "Choose a photo, video or song to play on a TV"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }

            Task { @MainActor in self?.pick(url) }
        }
    }
}
