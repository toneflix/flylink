import Foundation

/// Takes what the Share menu hands over and sends it to the paired device the panel shows. With none connected,
/// it opens the picker so it can go to a device nearby instead, paired or not.
@MainActor
final class ShareInbox {
    private let model: AppModel
    private lazy var picker = SharePicker(model: model, inbox: self)

    /// How long a share waits for a paired device when it launched the app, before offering devices nearby.
    private static let waitTries = 6

    init(model: AppModel) {
        self.model = model
    }

    func open(_ link: URL) {
        guard let request = ShareRequest.take(link), !request.isEmpty else { return }

        Task { await send(request) }
    }

    /// Sends to a paired device, or FlyyDrops to an unpaired one after its owner accepts.
    func send(_ request: ShareRequest, to device: DeviceState) {
        guard device.pairState == .paired else {
            model.flyyDrop(request.files, text: request.text, to: device.id)
            return
        }

        if !request.files.isEmpty {
            model.sendFiles(request.files, to: device.id)
        }
        request.texts.forEach { model.sendText($0, to: device.id) }
    }

    private func send(_ request: ShareRequest) async {
        guard let id = await pairedDevice(), let device = model.devices.first(where: { $0.id == id }) else {
            picker.show(request)
            return
        }

        send(request, to: device)
    }

    /// The paired device to send to, giving it a moment to connect when the share launched the app.
    private func pairedDevice() async -> String? {
        for _ in 0..<Self.waitTries {
            if let id = model.primaryId { return id }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        return nil
    }
}
