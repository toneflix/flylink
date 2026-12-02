import FlyyLinkKit

/// A feature of the iPhone app. Besides what it accepts, it declares what it sends and which phone features
/// it provides, so the identity tells computers exactly what this iPhone can do.
protocol PhonePlugin: Plugin {
    var outgoing: Set<String> { get }

    var features: Set<PhoneFeature> { get }
}

extension PhonePlugin {
    var outgoing: Set<String> { [] }

    var features: Set<PhoneFeature> { [] }
}

/// The app's plugins and what they add up to: the capabilities and features this iPhone announces.
struct PluginSet {
    /// What every link needs, whatever the plugins are.
    private static let baseIncoming: Set<String> = [PacketType.heartbeat, PacketType.features]
    private static let baseOutgoing: Set<String> = [PacketType.heartbeat, PacketType.features]

    let plugins: [PhonePlugin]
    let router: PluginRouter

    init(_ plugins: [PhonePlugin]) {
        self.plugins = plugins
        router = PluginRouter(plugins.map { $0 as Plugin })
    }

    var advertised: Advertised {
        Advertised(
            incoming: router.incomingCapabilities.union(Self.baseIncoming),
            outgoing: plugins.reduce(into: Self.baseOutgoing) { $0.formUnion($1.outgoing) },
            features: plugins.reduce(into: Set<PhoneFeature>()) { $0.formUnion($1.features) }
        )
    }
}

/// What this iPhone tells other devices it sends, accepts and has on.
struct Advertised: Equatable {
    var incoming: Set<String>
    var outgoing: Set<String>
    var features: Set<PhoneFeature>

    var phoneFeatures: PhoneFeatures { PhoneFeatures(reported: features) }
}
