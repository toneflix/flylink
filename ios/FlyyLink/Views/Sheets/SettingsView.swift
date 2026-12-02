import FlyyLinkKit
import SwiftUI

/// This iPhone's name, who may FlyyDrop to it, paired devices, and the Bluetooth link to a PC.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var editingName: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(model.local.defaultName, text: $name)
                        .focused($editingName)
                        .submitLabel(.done)
                        .onSubmit { model.rename(name) }
                } header: {
                    Text("Name")
                } footer: {
                    Text("This is what your computers and TVs call your \(model.local.defaultName).")
                }

                Section("Who can FlyyDrop to you") {
                    Picker("Who can FlyyDrop to you", selection: Binding(
                        get: { model.flyyDropReceiving },
                        set: { model.setFlyyDropReceiving($0) }
                    )) {
                        ForEach(FlyyDrop.Receiving.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Paired devices") {
                    if model.known.isEmpty {
                        Text("Devices you pair with show up here.")
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }
                    ForEach(model.known) { entry in
                        HStack(spacing: 12) {
                            Image(systemName: entry.deviceType.symbol)
                                .foregroundStyle(Theme.accent)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                Text(model.isConnected(entry.id) ? "Connected" : "Not connected")
                                    .font(.caption)
                                    .foregroundStyle(model.isConnected(entry.id) ? Theme.ok : Theme.onSurfaceVariant)
                            }
                            Spacer()
                            Button("Unpair", role: .destructive) { model.unpair(entry.id) }
                                .font(.subheadline)
                                .buttonStyle(.borderless)
                        }
                    }
                }

                PcLinkSection(link: model.pcLink)

                Section {
                    LabeledContent("Version", value: Self.version)
                    Link("Website", destination: URL(string: "https://flyylink.toneflix.net")!)
                    Link("Privacy", destination: URL(string: "https://flyylink.toneflix.net/privacy")!)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if editingName { model.rename(name) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear { name = model.deviceName }
            .onChange(of: editingName) { _, editing in
                if !editing { model.rename(name) }
            }
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// Shows the iPhone's notifications on a Windows PC over Bluetooth.
struct PcLinkSection: View {
    @ObservedObject var link: PcBluetoothLink

    var body: some View {
        Section {
            switch link.status {
            case .off:
                Text("Turn on Bluetooth to link a PC.").foregroundStyle(Theme.onSurfaceVariant)
            case .unauthorized:
                Button("Allow Bluetooth in Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            case .searching:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for PCs with FlyyLink open…").foregroundStyle(Theme.onSurfaceVariant)
                }
                ForEach(link.found) { pc in
                    Button {
                        link.link(pc)
                    } label: {
                        Label(pc.name, systemImage: "pc")
                    }
                }
                Button("Stop looking") { link.stopSearching() }
            case .connecting(let name), .waiting(let name):
                linkedRow(name, detail: link.status == .connecting(name) ? "Connecting…" : "Reconnects when it's nearby")
            case .linked(let name):
                linkedRow(name, detail: "Your notifications show on this PC")
            case .idle:
                if let pc = link.linked {
                    linkedRow(pc.name, detail: "Reconnects when it's nearby")
                } else {
                    Button {
                        link.search()
                    } label: {
                        Label("Link a PC", systemImage: "pc")
                    }
                }
            }
        } header: {
            Text("Notifications on a PC")
        } footer: {
            Text("Open FlyyLink on your Windows PC, link it here, then allow notifications when your iPhone asks. For calls and texts, also pair your iPhone in Windows Bluetooth settings.")
        }
    }

    private func linkedRow(_ name: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "pc").foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(Theme.onSurfaceVariant)
            }
            Spacer()
            Button("Forget", role: .destructive) { link.forget() }
                .font(.subheadline)
                .buttonStyle(.borderless)
        }
    }
}
