import QuickLook
import SwiftUI

@main
struct FlyyLinkApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Theme.accent)
        }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.enteredBackground()
            default: break
            }
        }
    }
}

/// The home screen with the pop-ups that can come up over it: pairing, FlyyDrop requests and received files.
struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HomeView()
            .sheet(item: pairingBinding) { device in
                PairSheet(device: device)
                    .presentationDetents([.medium])
                    .presentationCornerRadius(Theme.radiusLarge)
            }
            .overlay {
                // A second host, so a FlyyDrop request can show while no pairing sheet is up.
                Color.clear
                    .sheet(item: askBinding) { ask in
                        FlyyDropAskSheet(ask: ask)
                            .presentationDetents([.height(360)])
                            .presentationCornerRadius(Theme.radiusLarge)
                            .interactiveDismissDisabled()
                    }
                    .allowsHitTesting(false)
            }
            .quickLookPreview($model.opening)
            .alert("Something went wrong", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.dismissError() } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.error ?? "")
            }
    }

    /// Swiping the sheet away declines their request, or withdraws ours.
    private var pairingBinding: Binding<DeviceState?> {
        Binding(
            get: { model.pairing },
            set: { value in
                guard value == nil, let device = model.pairing else { return }

                if device.pairState == .requestedByPeer {
                    model.reject(device.id)
                } else {
                    model.unpair(device.id)
                }
            }
        )
    }

    private var askBinding: Binding<FlyyDropAsk?> {
        Binding(get: { model.pairing == nil ? model.flyyDropAsks.first : nil }, set: { _ in })
    }
}
