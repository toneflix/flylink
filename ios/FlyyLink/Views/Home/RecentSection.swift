import FlyyLinkKit
import SwiftUI

/// Files, links and text that came in or went out, newest first. Received files and links open on tap.
struct RecentSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(text: "Recent")
                Button("Clear") { withAnimation { model.clearRecent() } }
                    .font(.footnote.weight(.semibold))
                    .tint(Theme.accent)
            }

            VStack(spacing: 0) {
                ForEach(Array(model.recent.enumerated()), id: \.element.id) { index, activity in
                    if index > 0 { Divider().padding(.leading, 66) }
                    RecentRow(activity: activity) { open(activity) }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))

            Button {
                openFilesApp()
            } label: {
                Label("Received files are in the Files app", systemImage: "folder")
                    .font(.footnote.weight(.semibold))
            }
            .tint(Theme.accent)
            .padding(.horizontal, 4)
        }
    }

    private func open(_ activity: Activity) {
        switch activity.kind {
        case .received(let url), .link(let url): model.open(url)
        default: break
        }
    }

    /// Opens FlyyLink's folder in the Files app.
    private func openFilesApp() {
        let path = SharePlugin.received.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        if let url = URL(string: "shareddocuments://\(path)") { UIApplication.shared.open(url) }
    }
}

struct RecentRow: View {
    let activity: Activity
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: activity.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 40, height: 40)
                    .background(iconColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(activity.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let progress = activity.progress {
                        ProgressView(value: progress.fraction).tint(Theme.accent)
                        Text(Bytes.progress(progress)).font(.caption).foregroundStyle(Theme.onSurfaceVariant).monospacedDigit()
                    } else {
                        Text(activity.detail).font(.caption).foregroundStyle(Theme.onSurfaceVariant).lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                if !activity.isInProgress {
                    Text(activity.date, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(Theme.onSurfaceVariant)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .buttonStyle(PressableStyle())
        .disabled(!opens)
    }

    private var opens: Bool {
        switch activity.kind {
        case .received, .link: return true
        default: return false
        }
    }

    private var iconColor: Color {
        switch activity.kind {
        case .failed: return Theme.warn
        case .received, .sent: return Theme.ok
        default: return Theme.accent
        }
    }
}
