import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sends the iPhone's clipboard to computers with one tap. The system Paste button reads it without asking each time.
struct ClipboardCard: View {
    let plugin: ClipboardPlugin

    @State private var result: Result?
    @State private var freshCopy = false
    @Environment(\.scenePhase) private var scenePhase

    private enum Result: Equatable {
        case sent(Int)
        case empty
        case noComputer
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.cyan)
                .frame(width: 44, height: 44)
                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if freshCopy {
                        Circle()
                            .fill(Theme.gold)
                            .frame(width: 10, height: 10)
                            .offset(x: 3, y: -3)
                            .accessibilityHidden(true)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text("Clipboard")
                    .font(.body.weight(.semibold))
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }

            Spacer(minLength: 0)

            PasteButton(supportedContentTypes: [.plainText, .url, .image, .data]) { providers in
                Task { await send(providers) }
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .tint(Theme.cyan)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: result)
        .sensoryFeedback(trigger: result) { _, new in
            if case .sent = new { return .success }
            return new == nil ? nil : .warning
        }
        .onAppear(perform: checkForCopy)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkForCopy() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in checkForCopy() }
    }

    private var status: String {
        switch result {
        case .sent(let count) where count > 1: return String(localized: "Clipboard sent to \(count) computers")
        case .sent: return String(localized: "Clipboard sent")
        case .empty: return String(localized: "There's nothing on your clipboard")
        case .noComputer: return String(localized: "Connect a computer to send it there")
        case nil: return freshCopy ? String(localized: "You copied something. Tap Paste to send it.") : String(localized: "Send what you copied to your computers")
        }
    }

    @MainActor
    private func send(_ providers: [NSItemProvider]) async {
        guard !providers.isEmpty else {
            result = .empty
            return
        }
        guard !plugin.computers.isEmpty else {
            result = .noComputer
            return
        }

        let count = await plugin.send(providers)
        result = count > 0 ? .sent(count) : .empty
        if count > 0 {
            freshCopy = false
            UserDefaults.standard.set(UIPasteboard.general.changeCount, forKey: Self.sentChangeKey)
        }
    }

    /// Lights the dot when something new was copied since the last send, without reading the clipboard.
    private func checkForCopy() {
        let board = UIPasteboard.general
        let change = board.changeCount
        let seen = UserDefaults.standard.object(forKey: Self.sentChangeKey) as? Int

        freshCopy = change != seen && change != plugin.receivedChange && (board.hasStrings || board.hasImages || board.hasURLs)
        if freshCopy { result = nil }
    }

    private static let sentChangeKey = "clipboardSentChange"
}
