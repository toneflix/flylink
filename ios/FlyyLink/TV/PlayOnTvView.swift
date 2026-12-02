import FlyyLinkKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// "Play on TV": choose a photo, video or song, pick a TV, then control what it plays.
struct PlayOnTvView: View {
    @ObservedObject var model: PlayOnTvModel
    let onClose: () -> Void

    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let session = model.session {
                        TvSessionCard(session: session, model: model)
                    } else if let file = model.picked {
                        TvChoice(file: file, model: model)
                    } else {
                        choose
                    }

                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.goldDeep)
                    }
                }
                .padding(20)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.session)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.tvs)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Play on TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
        .onAppear(perform: model.search)
        .onChange(of: photo) { _, item in
            guard let item else { return }

            load(item)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, .image]) { result in
            guard case .success(let url) = result else { return }

            pickFile(url)
        }
    }

    private var choose: some View {
        VStack(spacing: 14) {
            Image(systemName: "tv.and.mediabox.fill")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Theme.onHero)
                .frame(width: 96, height: 96)
                .background(Theme.hero, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(.top, 12)

            Text("Show your photos, videos and music on your TV.")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)

            PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible, photoLibrary: .shared()) {
                ChoiceRow(icon: "photo.on.rectangle.angled", title: "Photos and videos", loading: loading)
            }
            .buttonStyle(PressScale())
            .disabled(loading)

            Button { importing = true } label: {
                ChoiceRow(icon: "music.note", title: "Music and other files", loading: false)
            }
            .buttonStyle(PressScale())
            .disabled(loading)
        }
    }

    /// Copies the photo or video out of the library, as JPEG or MP4 where it can, since most TVs can't play HEIC or HEVC.
    private func load(_ item: PhotosPickerItem) {
        loading = true

        Task {
            let file = try? await item.loadTransferable(type: CastableFile.self)

            loading = false
            photo = nil
            if let file { model.pick(file.url) }
        }
    }

    private func pickFile(_ url: URL) {
        loading = true

        Task {
            let copy = await Task.detached { () -> URL? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }

                return try? CastableFile.keep(url)
            }.value

            loading = false
            if let copy { model.pick(copy) }
        }
    }
}

/// A photo, video or song copied into the app, so the TV can read it for as long as it plays.
struct CastableFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .jpeg) { CastableFile(url: try keep($0.file)) }
        FileRepresentation(importedContentType: .mpeg4Movie) { CastableFile(url: try keep($0.file)) }
        FileRepresentation(importedContentType: .image) { CastableFile(url: try keep($0.file)) }
        FileRepresentation(importedContentType: .movie) { CastableFile(url: try keep($0.file)) }
    }

    /// Only the latest file is kept.
    static func keep(_ source: URL) throws -> URL {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("PlayOnTv", isDirectory: true)
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(Share.safeName(source.lastPathComponent))

        try? files.removeItem(at: folder)
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: source, to: target)
        return target
    }
}

private struct ChoiceRow: View {
    let icon: String
    let title: LocalizedStringKey
    let loading: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.cyan)
                .frame(width: 44, height: 44)
                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)

            Spacer(minLength: 0)

            if loading {
                ProgressView()
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

/// The picked file and the TVs around to play it on.
private struct TvChoice: View {
    let file: MediaFile
    @ObservedObject var model: PlayOnTvModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                KindChip(kind: CastKind.of(file.mime))

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Button(action: model.cancelPick) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .frame(width: 32, height: 32)
                        .background(Theme.background, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            }

            ForEach(model.tvs) { tv in
                Button { model.play(on: tv) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: tv.cast == nil ? "tv" : "airplayvideo")
                            .foregroundStyle(Theme.cyan)
                            .frame(width: 24)
                        Text(tv.name).font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
            }

            if model.searching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Looking for TVs…").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            } else if model.tvs.isEmpty {
                Button("Search again", action: model.search)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private var status: LocalizedStringKey {
        if !model.tvs.isEmpty { return "Tap a TV to play on it" }

        return model.searching ? "Looking for TVs…" : "We couldn't find any TVs"
    }
}

/// What plays on the TV, with pause, stop and a bar to jump around.
private struct TvSessionCard: View {
    let session: TvSession
    @ObservedObject var model: PlayOnTvModel

    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: 18) {
            KindChip(kind: session.kind, large: true)

            VStack(spacing: 4) {
                Text(session.name).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text("On \(session.tv.name)").font(.subheadline).foregroundStyle(.secondary)
            }

            if session.duration > 0 {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { scrubbing ?? Double(session.position) },
                            set: { scrubbing = $0 }
                        ),
                        in: 0...Double(session.duration)
                    ) { editing in
                        if !editing, let target = scrubbing {
                            model.seek(to: Int64(target))
                            scrubbing = nil
                        }
                    }
                    .tint(Theme.gold)

                    HStack {
                        Text(Self.time(Int64(scrubbing ?? Double(session.position))))
                        Spacer()
                        Text(Self.time(session.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 28) {
                if session.state == .loading {
                    ProgressView().frame(width: 62, height: 62)
                } else if session.kind != .photo {
                    RoundKey(
                        icon: session.state == .paused ? "play.fill" : "pause.fill",
                        label: session.state == .paused ? String(localized: "Play") : String(localized: "Pause"),
                        solid: true,
                        action: model.togglePause
                    )
                }
                RoundKey(icon: "stop.fill", label: String(localized: "Stop"), action: model.stop)
            }

            Text("Keep FlyyLink open while your TV plays.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
    }

    private static func time(_ ms: Int64) -> String {
        let seconds = Int(ms / 1000)
        let hours = seconds / 3600

        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct KindChip: View {
    let kind: CastKind?
    var large = false

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: large ? 30 : 17, weight: .semibold))
            .foregroundStyle(large ? Theme.onHero : Theme.cyan)
            .frame(width: large ? 80 : 44, height: large ? 80 : 44)
            .background {
                let shape = RoundedRectangle(cornerRadius: large ? 24 : 14, style: .continuous)
                if large {
                    shape.fill(Theme.hero)
                } else {
                    shape.fill(Theme.tint)
                }
            }
    }

    private var icon: String {
        switch kind {
        case .photo: return "photo"
        case .music: return "music.note"
        default: return "film"
        }
    }
}
