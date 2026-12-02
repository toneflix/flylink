import Foundation

/// The App Group the app and its Share extension share: settings, this device's certificate and paired devices.
enum AppGroup {
    static let id = "group.com.toneflix.flyylink"

    static let defaults = UserDefaults(suiteName: id) ?? .standard

    static var folder: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
}
