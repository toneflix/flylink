import Darwin
import Foundation

/// Lets computers find the iPhone without broadcasts. iOS only sends and hears UDP broadcasts with Apple's
/// multicast entitlement, so this sends the identity straight to every address on the iPhone's local networks.
/// A computer that hears it connects back, as it does for a broadcast.
struct UnicastAnnouncer {
    /// Networks bigger than this are only swept around our own address.
    static let maxHosts: UInt32 = 1024

    enum Result: Equatable {
        case sent
        /// iOS refused every send, which is what Local Network privacy does while FlyyLink isn't allowed.
        case blocked
        case nothingToSend
    }

    let port: UInt16

    /// Sends `datagram` to each of `hosts` over one socket. Call off the main thread.
    func announce(_ datagram: Data, to hosts: [String]) -> Result {
        guard !hosts.isEmpty else { return .nothingToSend }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return .blocked }
        defer { close(fd) }

        var sent = false
        var blocked = true

        for host in hosts {
            var result = send(datagram, to: host, over: fd)
            if result == ENOBUFS {
                // The Wi-Fi queue is full; give it a moment to drain.
                usleep(2000)
                result = send(datagram, to: host, over: fd)
            }

            switch result {
            case 0: sent = true
            case EHOSTUNREACH, EPERM: break
            default: blocked = false
            }
        }

        if sent { return .sent }
        return blocked ? .blocked : .sent
    }

    private func send(_ data: Data, to host: String, over fd: Int32) -> Int32 {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return EINVAL }

        let result = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        return result < 0 ? errno : 0
    }

    /// Every other address on the IPv4 networks this device is on: Wi-Fi, and the hotspot it shares.
    static func localHosts() -> [String] {
        var hosts: [String] = []
        var seen = Set<String>()

        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return hosts }
        defer { freeifaddrs(list) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(bitPattern: entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = entry.pointee.ifa_netmask
            else { continue }

            let own = UInt32(bigEndian: address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            var mask = UInt32(bigEndian: netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            if ~mask >= maxHosts { mask = 0xFFFF_FF00 }

            let network = own & mask
            let broadcast = network | ~mask
            guard broadcast > network + 1 else { continue }

            for value in (network + 1)..<broadcast where value != own {
                let host = text(of: value)
                if seen.insert(host).inserted { hosts.append(host) }
            }
        }

        return hosts
    }

    private static func text(of value: UInt32) -> String {
        "\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
    }
}
