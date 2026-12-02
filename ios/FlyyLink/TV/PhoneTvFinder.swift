import Darwin
import FlyyLinkKit
import Foundation
import Network

/// Finds TVs on an iPhone. Multicast needs an entitlement Apple grants on request, so this also asks every address on
/// the Wi-Fi network directly over SSDP, and finds Cast TVs through Bonjour, neither of which needs it.
enum PhoneTvFinder {
    static func search(timeout: TimeInterval = 3) async -> [TvRenderer] {
        async let multicast = TvFinder.search(timeout: timeout)
        async let bonjour = CastBrowser.search(timeout: timeout)
        let direct = await UnicastSsdp.search(timeout: timeout)
        let found = await multicast

        let cast = found.filter { $0.cast != nil } + (await bonjour)
        let dlna = found.filter { $0.cast == nil } + direct
        return TvFinder.merge(dlna: dlna, cast: cast)
    }
}

/// Asks each address on the local network whether it plays media, and describes the TVs that answer.
private enum UnicastSsdp {
    static func search(timeout: TimeInterval) async -> [TvRenderer] {
        let locations = await Task.detached { collectLocations(timeout: timeout) }.value

        return await withTaskGroup(of: TvRenderer?.self) { group in
            for location in locations {
                group.addTask { await describe(location) }
            }

            var found: [TvRenderer] = []
            for await tv in group {
                if let tv, !found.contains(where: { $0.id == tv.id }) { found.append(tv) }
            }
            return found
        }
    }

    /// Sends a search to every neighbour and gathers the description location of each reply. Blocks.
    private static func collectLocations(timeout: TimeInterval) -> [String] {
        let hosts = LocalSubnet.neighbours()
        guard !hosts.isEmpty else { return [] }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        let message = Array(Ssdp.searchMessage(target: Ssdp.renderer, waitSeconds: 1).utf8)
        for host in hosts {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = Ssdp.port.bigEndian
            address.sin_addr = host

            _ = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var locations: [String] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeout)

        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }

            var wait = timeval(tv_sec: Int(left), tv_usec: Int32((left - floor(left)) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 { break }

            if let reply = Ssdp.parse(String(decoding: buffer[0..<count], as: UTF8.self)), !locations.contains(reply.location) {
                locations.append(reply.location)
            }
        }

        return locations
    }

    private static func describe(_ location: String) async -> TvRenderer? {
        guard let url = URL(string: location) else { return nil }

        let request = URLRequest(url: url, timeoutInterval: 3)
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }

        return TvRenderer.parse(String(decoding: data, as: UTF8.self), location: location)
    }
}

/// The other addresses on the Wi-Fi network, at most the 254 around this phone.
private enum LocalSubnet {
    static func neighbours() -> [in_addr] {
        guard let (own, mask) = wifiAddress() else { return [] }

        let wide = max(mask, 0xFFFF_FF00)
        let network = own & wide
        let broadcast = network | ~wide
        guard broadcast > network &+ 1 else { return [] }

        return (network + 1..<broadcast).filter { $0 != own }.map { in_addr(s_addr: $0.bigEndian) }
    }

    /// This phone's IPv4 address and netmask on Wi-Fi, in host byte order.
    private static func wifiAddress() -> (UInt32, UInt32)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard String(cString: entry.ifa_name) == "en0",
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = entry.ifa_netmask
            else { continue }

            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return (own, mask)
        }

        return nil
    }
}

/// Finds Cast TVs through Bonjour and looks up each one's address.
private enum CastBrowser {
    static func search(timeout: TimeInterval) async -> [TvRenderer] {
        let results = await browse(timeout: timeout)

        return await withTaskGroup(of: TvRenderer?.self) { group in
            for result in results {
                group.addTask { await resolve(result) }
            }

            var found: [TvRenderer] = []
            for await tv in group {
                if let tv, !found.contains(where: { $0.id == tv.id }) { found.append(tv) }
            }
            return found
        }
    }

    private static func browse(timeout: TimeInterval) async -> Set<NWBrowser.Result> {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        let queue = DispatchQueue(label: "cast.browser")
        let latest = Found()

        browser.browseResultsChangedHandler = { results, _ in latest.results = results }
        browser.start(queue: queue)
        try? await Task.sleep(for: .seconds(timeout))

        return queue.sync {
            browser.cancel()
            return latest.results
        }
    }

    /// The browser's latest results, only touched on its queue.
    private final class Found: @unchecked Sendable {
        var results = Set<NWBrowser.Result>()
    }

    /// Connects briefly to learn the TV's address, which Bonjour only gives as a name.
    private static func resolve(_ result: NWBrowser.Result) async -> TvRenderer? {
        guard case .service(let instance, _, _, _) = result.endpoint else { return nil }

        var fields: [String: String] = [:]
        if case .bonjour(let record) = result.metadata {
            fields = record.dictionary.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
        }

        guard let host = await address(of: result.endpoint) else { return nil }

        let name = fields["fn"].flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? instance
        return TvRenderer(id: "cast:" + (fields["id"] ?? instance), name: name, cast: CastEndpoint(host: host.ip, port: host.port))
    }

    private static func address(of endpoint: NWEndpoint) async -> (ip: String, port: UInt16)? {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        if let options = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            options.version = .v4
        }

        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "cast.resolve")

        return await withCheckedContinuation { done in
            var finished = false
            let finish: ((ip: String, port: UInt16)?) -> Void = { found in
                guard !finished else { return }

                finished = true
                connection.stateUpdateHandler = nil
                connection.cancel()
                done.resume(returning: found)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else { return finish(nil) }

                    switch host {
                    case .ipv4(let ip): finish(("\(ip)".components(separatedBy: "%").first ?? "\(ip)", port.rawValue))
                    default: finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { finish(nil) }
        }
    }
}
