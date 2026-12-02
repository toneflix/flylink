import FlyyLinkKit
import Foundation
import UIKit

/// This iPhone as other devices see it. The app and the Share extension read the same id, name, certificate
/// and announced capabilities from the App Group, so to computers they are one device.
final class LocalDevice: @unchecked Sendable {
    static let shared = LocalDevice()

    let id: String
    let type: DeviceType

    private let defaults = AppGroup.defaults
    private let lock = NSLock()
    private var certificate: DeviceCertificate?

    private init() {
        type = UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone

        if let stored = defaults.string(forKey: Keys.deviceId), DeviceIdentity.isValidDeviceId(stored) {
            id = stored
        } else {
            id = DeviceIdentity.newDeviceId()
            defaults.set(id, forKey: Keys.deviceId)
        }
    }

    /// iOS only tells apps the generic model name, so the user names the device in Settings.
    var name: String {
        get { defaults.string(forKey: Keys.name) ?? defaultName }
        set { defaults.set(DeviceIdentity.sanitizeName(newValue, fallback: defaultName), forKey: Keys.name) }
    }

    var defaultName: String { type == .tablet ? "iPad" : "iPhone" }

    /// What the app last announced. The Share extension has no plugins of its own, so it announces the same.
    var advertised: Advertised {
        get {
            Advertised(
                incoming: Set(defaults.stringArray(forKey: Keys.incoming) ?? []),
                outgoing: Set(defaults.stringArray(forKey: Keys.outgoing) ?? []),
                features: Set((defaults.stringArray(forKey: Keys.features) ?? []).compactMap(PhoneFeature.init(rawValue:)))
            )
        }
        set {
            defaults.set(newValue.incoming.sorted(), forKey: Keys.incoming)
            defaults.set(newValue.outgoing.sorted(), forKey: Keys.outgoing)
            defaults.set(newValue.features.map(\.rawValue).sorted(), forKey: Keys.features)
        }
    }

    func identity(_ advertised: Advertised) -> DeviceIdentity {
        DeviceIdentity(
            deviceId: id,
            deviceName: name,
            deviceType: type,
            incomingCapabilities: advertised.incoming,
            outgoingCapabilities: advertised.outgoing,
            features: advertised.phoneFeatures
        )
    }

    /// The certificate for this id, made on first use. Slow the first time, so call it off the main thread.
    func loadCertificate() throws -> DeviceCertificate {
        try lock.withLock {
            if let certificate { return certificate }

            let loaded = try readOrCreateCertificate()
            certificate = loaded

            return loaded
        }
    }

    private func readOrCreateCertificate() throws -> DeviceCertificate {
        let files = FileManager.default
        let folder = AppGroup.folder.appendingPathComponent("Identity", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        let certURL = folder.appendingPathComponent("device.crt")
        let keyURL = folder.appendingPathComponent("device.key")

        // Peers refuse a certificate whose common name isn't the id we announce.
        if let der = try? Data(contentsOf: certURL),
           let pem = try? String(contentsOf: keyURL, encoding: .utf8),
           let stored = try? DeviceCertificate(certificateDER: Array(der), privateKeyPEM: pem),
           stored.deviceId == id {
            return stored
        }

        let created = try DeviceCertificate.generate(deviceId: id)
        try Data(created.certificateDER).write(to: certURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try Data(created.privateKeyPEM.utf8).write(to: keyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        return created
    }

    private enum Keys {
        static let deviceId = "deviceId"
        static let name = "deviceName"
        static let incoming = "advertisedIncoming"
        static let outgoing = "advertisedOutgoing"
        static let features = "advertisedFeatures"
    }
}
