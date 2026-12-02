import Combine
import Foundation
import UniformTypeIdentifiers

/// What is playing on a TV right now. Times are in milliseconds; a duration of 0 means unknown.
public struct TvSession: Equatable {
    public var tv: TvRenderer
    /// What the card shows: the file's name, or the page's title for a video from the browser.
    public var name: String
    public var kind: CastKind
    public var state: CastState = .loading
    public var position: Int64 = 0
    public var duration: Int64 = 0

    public static func == (lhs: TvSession, rhs: TvSession) -> Bool {
        lhs.tv == rhs.tv && lhs.name == rhs.name && lhs.state == rhs.state && lhs.position == rhs.position && lhs.duration == rhs.duration
    }
}

/// "Play on TV": finds DLNA and Google Cast TVs, serves the chosen file to one and controls what it plays.
/// Each app adds its own way to choose a file. Mirrors PlayOnTv.kt.
@MainActor
public final class PlayOnTvModel: ObservableObject {
    @Published public private(set) var tvs: [TvRenderer] = []
    @Published public private(set) var searching = false
    @Published public private(set) var session: TvSession?
    /// A file picked to play, waiting for a TV to be chosen.
    @Published public var picked: MediaFile?
    @Published public private(set) var error: String?

    private let seen = TvList()
    private var server: MediaServer?
    private var player: TvPlayer?
    private var watcher: Task<Void, Never>?
    private var looking: Task<Void, Never>?

    private let finder: @Sendable () async -> [TvRenderer]

    /// `finder` searches the network once; apps that can't use multicast pass their own. With `searchesNow` false,
    /// call `startSearching()` when TVs should be looked for.
    public init(finder: @escaping @Sendable () async -> [TvRenderer] = { await TvFinder.search() }, searchesNow: Bool = true) {
        self.finder = finder
        if searchesNow { startSearching() }
    }

    public func search() {
        guard !searching else { return }

        searching = true
        Task {
            tvs = seen.update(await finder())
            searching = false
        }
    }

    /// Searches now and again every 30 seconds, so the list follows TVs as they come and go.
    public func startSearching() {
        guard looking == nil else { return }

        looking = Task { [weak self] in
            while !Task.isCancelled {
                self?.search()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    public func stopSearching() {
        looking?.cancel()
        looking = nil
    }

    public func pick(_ url: URL) {
        guard let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType, CastKind.of(mime) != nil else { return }

        error = nil
        picked = MediaFile(url: url, mime: mime)
        search()
    }

    public func play(on tv: TvRenderer) {
        guard let file = picked, let kind = CastKind.of(file.mime) else { return }

        picked = nil
        start(on: tv, name: file.name, kind: kind, mime: file.mime, size: file.size) { [weak self] in
            guard let self else { throw CancellationError() }

            let media = try self.mediaServer()
            media.clear()
            return try media.share(file, tvHost: tv.host)
        }
    }

    /// Plays a video or song straight from the web, such as one the browser add-on found on a page.
    public func play(url: String, title: String, mime: String, on tv: TvRenderer) {
        start(on: tv, name: title, kind: CastKind.of(mime) ?? .video, mime: mime, size: nil) { url }
    }

    private func start(on tv: TvRenderer, name: String, kind: CastKind, mime: String, size: Int64?, address: @escaping () throws -> String) {
        error = nil
        watcher?.cancel()

        let previous = player
        let tvPlayer = TvPlayer(tv: tv)
        player = tvPlayer
        session = TvSession(tv: tv, name: name, kind: kind)

        Task {
            try? await previous?.stop()

            do {
                try await tvPlayer.play(url: try address(), title: name, mime: mime, size: size)
                watch(tvPlayer)
            } catch {
                end()
                self.error = "Couldn't play on \(tv.name)"
            }
        }
    }

    public func togglePause() {
        guard var current = session, let player else { return }

        let paused = current.state == .paused
        current.state = paused ? .playing : .paused
        session = current

        Task {
            if paused {
                try? await player.resume()
            } else {
                try? await player.pause()
            }
        }
    }

    public func seek(to positionMs: Int64) {
        guard let player else { return }

        session?.position = positionMs
        Task { try? await player.seek(positionMs) }
    }

    public func stop() {
        let tvPlayer = player

        end()
        Task { try? await tvPlayer?.stop() }
    }

    public func cancelPick() {
        picked = nil
    }

    /// Follows the TV about once a second, and ends the session once it stops on its own.
    private func watch(_ tvPlayer: TvPlayer) {
        watcher = Task { [weak self] in
            var started = false

            while !Task.isCancelled {
                let state = try? await tvPlayer.state()
                let position = try? await tvPlayer.position()

                guard let self, self.player?.tv == tvPlayer.tv, var current = self.session else { return }

                if state == .playing || state == .paused { started = true }

                if started, state == .stopped, current.kind != .photo {
                    self.end()
                    return
                }

                current.state = state ?? current.state
                current.position = position?.position ?? current.position
                if let duration = position?.duration, duration > 0 { current.duration = duration }
                self.session = current

                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func end() {
        watcher?.cancel()
        watcher = nil
        player = nil
        server?.clear()
        session = nil
    }

    private func mediaServer() throws -> MediaServer {
        if let server { return server }

        let created = try MediaServer()
        server = created
        return created
    }
}
