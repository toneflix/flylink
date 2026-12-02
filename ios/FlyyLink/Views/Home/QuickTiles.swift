import FlyyLinkKit
import SwiftUI

/// What to do with the device the home screen shows.
struct QuickTiles: View {
    let device: DeviceState

    @EnvironmentObject private var model: AppModel
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var writesLink = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            Tile(icon: "photo.on.rectangle", title: "Send photos") { picksPhotos = true }
            Tile(icon: "doc.badge.arrow.up", title: "Send files") { picksFiles = true }
            Tile(icon: "link", title: "Open link") { writesLink = true }
        }
        .sendPickers(photos: $picksPhotos, files: $picksFiles) { urls, owned in
            model.sendFiles(urls, to: device.id, owned: owned)
        }
        .sheet(isPresented: $writesLink) {
            LinkSheet(deviceName: device.name) { text in model.sendText(text, to: device.id) }
                .presentationDetents([.height(260)])
        }
    }
}

/// Types or pastes a link to open on the other device. Plain text lands on its clipboard instead.
struct LinkSheet: View {
    let deviceName: String
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Open on \(deviceName)").font(.title3.weight(.bold))

            HStack(spacing: 10) {
                TextField("Paste or type a link", text: $text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(14)
                    .background(Theme.surfaceVariant, in: RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first { text = first }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.roundedRectangle(radius: Theme.radiusSmall))
            }

            Button(action: send) {
                Text("Send").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(20)
        .onAppear { focused = true }
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        onSend(trimmed)
        dismiss()
    }
}
