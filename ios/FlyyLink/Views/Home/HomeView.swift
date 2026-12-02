import FlyyLinkKit
import SwiftUI

/// The one main screen: the connected computer or TV up top, what to do with it, FlyyDrop, devices nearby and Recent.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if model.localNetworkBlocked {
                        SetupCard(
                            icon: "wifi.exclamationmark",
                            title: "Let FlyyLink use your Wi-Fi",
                            hint: "Turn on Local Network for FlyyLink so it can find your computers and TVs.",
                            button: "Open Settings"
                        ) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }

                    if model.paired.count > 1 {
                        DeviceSwitcher()
                    }

                    if let device = model.focused {
                        ConnectedHero(device: device, sharedWithOthers: model.paired.count > 1)
                            .id(device.id)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        QuickTiles(device: device)
                    } else {
                        SearchingHero(hasNearby: model.nearby.contains { $0.canPair })
                    }

                    FlyyDropCard()

                    if !model.nearby.filter(\.canPair).isEmpty {
                        NearbySection()
                    }

                    if !model.recent.isEmpty {
                        RecentSection()
                    }

                    Text("This \(model.local.defaultName): \(model.deviceName)")
                        .font(.caption)
                        .foregroundStyle(Theme.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, 24)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.devices)
            }
            .background(Theme.background.ignoresSafeArea())
            .refreshable { model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        FlyyLinkMark()
                            .fill(FlyyLinkMark.gradient)
                            .frame(width: 26, height: 26)
                        Text("FlyyLink").font(.title2.weight(.bold)).tracking(-0.5)
                    }
                    .accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .toolbarBackground(Theme.background, for: .navigationBar)
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        // Pairing and FlyyDrop requests come up as sheets of their own, which can't show over Settings.
        .onChange(of: model.pairing?.id) { _, id in if id != nil { showsSettings = false } }
        .onChange(of: model.flyyDropAsks.first?.id) { _, id in if id != nil { showsSettings = false } }
    }
}

/// The paired devices, all connected at once. Tapping one shows it in the hero and points the tiles at it.
struct DeviceSwitcher: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Your devices", trailing: "\(model.paired.count) connected")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(model.paired) { device in
                        chip(device, isFocused: device.id == model.focused?.id)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }

    private func chip(_ device: DeviceState, isFocused: Bool) -> some View {
        Button {
            withAnimation { model.focusedId = device.id }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: device.type.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 30)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(Theme.ok).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Theme.surface, lineWidth: 2))
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(isFocused ? "Shown" : "Connected").font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                }
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 10)
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .background(isFocused ? Theme.tint : Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isFocused ? Theme.accent : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Show \(device.name)")
    }
}

/// The gold card for the connected device.
struct ConnectedHero: View {
    let device: DeviceState
    let sharedWithOthers: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Pill {
                    Circle().fill(Theme.ok).frame(width: 8, height: 8)
                    Text("Connected")
                }
                Spacer()
                if let battery = device.battery {
                    BatteryRing(status: battery)
                } else {
                    Image(systemName: "wifi")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.onHero.opacity(0.8))
                        .accessibilityLabel("Wi-Fi")
                }
            }

            DeviceArt(type: device.type, width: 180)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 4) {
                Text(device.name)
                    .font(.title2.weight(.bold))
                    .tracking(-0.5)
                Text(sharedWithOthers ? "Syncing with all your devices" : "Syncing")
                    .font(.subheadline)
                    .opacity(0.82)
            }
            .foregroundStyle(Theme.onHero)
        }
        .padding(22)
        .background(Theme.hero, in: RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
    }
}

/// Shown while no paired device is connected: a pulse behind a laptop while FlyyLink looks.
struct SearchingHero: View {
    let hasNearby: Bool
    @State private var pulsing = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Theme.tint)
                    .frame(width: 110, height: 110)
                    .scaleEffect(pulsing ? 1.6 : 1)
                    .opacity(pulsing ? 0 : 1)
                LaptopArt(width: 120)
            }
            .frame(height: 120)
            .onAppear {
                withAnimation(.easeOut(duration: 2).repeatForever(autoreverses: false)) { pulsing = true }
            }

            Text(hasNearby ? "Pick a device to pair" : "Looking for your devices")
                .font(.title3.weight(.bold))

            if !hasNearby {
                Text("Open FlyyLink on your computer or TV, and make sure it's on the same Wi-Fi as your \(LocalDevice.shared.defaultName).")
                    .font(.subheadline)
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 30)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
    }
}
