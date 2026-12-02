import FlyyLinkKit
import SwiftUI

/// One square action: an icon on a cyan chip over a short label.
struct Tile: View {
    let icon: String
    let title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                IconChip(icon: icon)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .padding(.horizontal, 8)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}

/// The rounded cyan square behind an action's icon.
struct IconChip: View {
    let icon: String
    var size: CGFloat = 48

    var body: some View {
        RoundedRectangle(cornerRadius: size / 3, style: .continuous)
            .fill(Theme.tint)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: icon)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(Theme.onTint)
            )
    }
}

/// A wide row action: icon chip, title, a line under it and a chevron.
struct RowAction: View {
    let icon: String
    let title: String
    let detail: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                IconChip(icon: icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(Theme.onSurfaceVariant).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.onSurfaceVariant)
            }
            .card(padding: 14)
        }
        .buttonStyle(PressableStyle())
    }
}

struct SectionTitle: View {
    let text: String
    var trailing: String?

    var body: some View {
        HStack {
            Text(text).font(.headline)
            Spacer()
            if let trailing {
                Text(trailing).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ok)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// A small rounded label on the gold hero, such as "Connected".
struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 7) { content }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.onHero)
            .padding(.vertical, 6)
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .background(Theme.onHero.opacity(0.1), in: Capsule())
    }
}

/// A cyan card asking the user to allow something, with one button.
struct SetupCard: View {
    let icon: String
    let title: String
    let hint: String
    let button: String
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.onSetup)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(hint).font(.footnote).opacity(0.85)
                }
                .foregroundStyle(Theme.onSetup)
            }
            Button(button, action: action)
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .font(.subheadline.weight(.semibold))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.setup, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

/// Shrinks a little while pressed, so tiles feel like buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A battery level as a small ring with the percentage inside.
struct BatteryRing: View {
    let status: BatteryStatus
    var color: Color = Theme.onHero

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(status.charge) / 100)
                .stroke(status.isLow ? Color.red : color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if status.isCharging {
                Image(systemName: "bolt.fill").font(.system(size: 13, weight: .bold))
            } else {
                Text("\(status.charge)").font(.system(size: 12, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(color)
        .frame(width: 40, height: 40)
        .accessibilityElement()
        .accessibilityLabel("Battery \(status.charge) percent\(status.isCharging ? ", charging" : "")")
    }
}

/// A drawn device in FlyyLink's style: dark body, light screen.
struct DeviceArt: View {
    let type: DeviceType
    var width: CGFloat

    var body: some View {
        switch type {
        case .tv: TvArt(width: width)
        case .phone, .tablet: PhoneArt(height: width * 0.8)
        case .desktop, .laptop: LaptopArt(width: width)
        }
    }
}

struct LaptopArt: View {
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: width * 0.06, style: .continuous)
                .fill(Theme.deviceBody)
                .frame(width: width, height: width * 0.63)
                .overlay(
                    RoundedRectangle(cornerRadius: width * 0.035, style: .continuous)
                        .fill(Theme.deviceScreen)
                        .padding(width * 0.028)
                        .overlay(alignment: .topTrailing) {
                            // The FlyyLink panel, open on the screen.
                            RoundedRectangle(cornerRadius: width * 0.03, style: .continuous)
                                .fill(Theme.cyan)
                                .frame(width: width * 0.3, height: width * 0.12)
                                .padding(width * 0.07)
                        }
                )
            UnevenRoundedRectangle(bottomLeadingRadius: width * 0.05, bottomTrailingRadius: width * 0.05)
                .fill(Theme.deviceBase)
                .frame(width: width * 1.17, height: width * 0.055)
        }
        .accessibilityHidden(true)
    }
}

struct TvArt: View {
    let width: CGFloat

    var body: some View {
        VStack(spacing: width * 0.03) {
            RoundedRectangle(cornerRadius: width * 0.04, style: .continuous)
                .fill(Theme.deviceBody)
                .frame(width: width, height: width * 0.58)
                .overlay(
                    RoundedRectangle(cornerRadius: width * 0.02, style: .continuous)
                        .fill(Theme.hero)
                        .padding(width * 0.025)
                        .overlay(FlyyLinkMark().fill(FlyyLinkMark.gradient).frame(width: width * 0.2, height: width * 0.2))
                )
            Capsule().fill(Theme.deviceBase).frame(width: width * 0.36, height: width * 0.04)
        }
        .accessibilityHidden(true)
    }
}

struct PhoneArt: View {
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: height * 0.1, style: .continuous)
            .fill(Theme.deviceBody)
            .frame(width: height * 0.5, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: height * 0.07, style: .continuous)
                    .fill(Theme.deviceScreen)
                    .padding(height * 0.035)
            )
            .accessibilityHidden(true)
    }
}
