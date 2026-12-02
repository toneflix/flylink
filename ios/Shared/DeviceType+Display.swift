import FlyyLinkKit

/// "Phone", "TV" or "Computer", for rows and labels.
extension DeviceType {
    var label: String {
        switch self {
        case .phone: return "Phone"
        case .tablet: return "Tablet"
        case .tv: return "TV"
        case .desktop, .laptop: return "Computer"
        }
    }

    var symbol: String {
        switch self {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .tv: return "tv"
        case .desktop: return "desktopcomputer"
        case .laptop: return "laptopcomputer"
        }
    }
}
