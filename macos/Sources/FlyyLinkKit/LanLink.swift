import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS

/// LAN discovery and connection setup from the KDE Connect protocol.
///
/// 1. We broadcast our identity over UDP to port 1716.
/// 2. A peer that hears it opens a TCP connection to our tcpPort and sends its identity.
/// 3. The socket is upgraded to TLS. The side that opened the TCP connection is the TLS server.
/// 4. With protocol v8, both sides send their identity again over TLS.
///
/// Mirrors android/protocol/.../LanLink.kt.
public final class LanLink {
    public typealias LinkCallback = (DeviceLink) -> Void

    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    private let identityProvider: () -> DeviceIdentity
    private let trustStore: TrustStore
    private let onLink: LinkCallback
    private let isConnected: (String) -> Bool
    private let udpPortNumber: UInt16
    private let tcpPorts: ClosedRange<UInt16>
    private let serverContext: NIOSSLContext
    private let clientContext: NIOSSLContext
    private var tcpChannel: Channel?
    private var udpChannel: Channel?

    /// Port the TCP listener is bound to, once started.
    public private(set) var tcpPort: UInt16?

    public init(
        identityProvider: @escaping () -> DeviceIdentity,
        certificate: DeviceCertificate,
        trustStore: TrustStore,
        udpPort: UInt16 = FlyyLinkKit.udpPort,
        tcpPorts: ClosedRange<UInt16> = FlyyLinkKit.tcpPortRange,
        isConnected: @escaping (String) -> Bool = { _ in false },
        onLink: @escaping LinkCallback
    ) throws {
        self.identityProvider = identityProvider
        self.trustStore = trustStore
        self.onLink = onLink
        self.isConnected = isConnected
        self.udpPortNumber = udpPort
        self.tcpPorts = tcpPorts

        // Every device is self-signed, so the handshake accepts any certificate and
        // LinkHandler checks it afterwards against the device id and the trust store.
        var server = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(certificate.nioCertificate)],
            privateKey: .privateKey(certificate.nioPrivateKey)
        )
        server.certificateVerification = .noHostnameVerification
        serverContext = try NIOSSLContext(configuration: server)

        var client = TLSConfiguration.makeClientConfiguration()
        client.certificateChain = [.certificate(certificate.nioCertificate)]
        client.privateKey = .privateKey(certificate.nioPrivateKey)
        client.certificateVerification = .noHostnameVerification
        clientContext = try NIOSSLContext(configuration: client)
    }

    // The last reference can be dropped on one of the group's own threads, where a blocking shutdown traps.
    deinit {
        group.shutdownGracefully { _ in }
    }

    /// Binds the TCP listener and the UDP discovery port. Call off the main thread if you can.
    public func start() throws {
        tcpChannel = try bindTCP()
        tcpPort = tcpChannel?.localAddress?.port.flatMap { UInt16(exactly: $0) }

        // If the port is taken (for example by KDE Connect) we can still be found over TCP.
        udpChannel = try? DatagramBootstrap(group: group)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            // NIO reads datagrams into 2 KB buffers by default, which cuts off identities with many capabilities.
            .channelOption(ChannelOptions.recvAllocator, value: FixedSizeRecvByteBufferAllocator(capacity: Self.maxDatagram))
            .channelInitializer { channel in
                channel.pipeline.addHandler(DiscoveryHandler(link: self))
            }
            .bind(host: "0.0.0.0", port: Int(udpPortNumber))
            .wait()
    }

    public func stop() {
        tcpChannel?.close(promise: nil)
        udpChannel?.close(promise: nil)
        tcpChannel = nil
        udpChannel = nil
        tcpPort = nil
    }

    /// The largest announcement we read, the most a UDP datagram can carry.
    static let maxDatagram = 65_507

    /// How an identity broadcast went.
    public enum BroadcastResult: Equatable {
        case sent
        /// macOS refused to send, which is what Local Network privacy does when FlyLink isn't allowed.
        case blocked
        case failed
    }

    /// Sends our identity to everyone on the local network: to 255.255.255.255 and to each network's own
    /// broadcast address, so it reaches every network this Mac is on and not only the default one.
    /// A plain BSD socket keeps this independent of the event loops.
    @discardableResult
    public func broadcastIdentity(to address: String? = nil) -> BroadcastResult {
        guard let data = try? currentIdentity().announcement().serialize() else { return .failed }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return .failed }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        let errors = (address.map { [$0] } ?? Self.broadcastAddresses()).map { send(data, to: $0, over: fd) }

        if errors.contains(0) { return .sent }
        if errors.contains(EHOSTUNREACH) { return .blocked }
        return .failed
    }

    /// 255.255.255.255 plus the broadcast address of each IPv4 network this Mac is on.
    static func broadcastAddresses() -> [String] {
        var addresses = ["255.255.255.255"]

        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return addresses }
        defer { freeifaddrs(list) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(bitPattern: entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = entry.pointee.ifa_netmask else { continue }

            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            var broadcast = in_addr(s_addr: ip | ~mask)

            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &broadcast, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }

            let text = String(cString: buffer)
            if !addresses.contains(text) { addresses.append(text) }
        }

        return addresses
    }

    /// Sends one datagram and returns 0, or the errno it failed with.
    private func send(_ data: Data, to address: String, over fd: Int32) -> Int32 {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = udpPortNumber.bigEndian
        guard inet_pton(AF_INET, address, &addr.sin_addr) == 1 else { return EINVAL }

        let sent = data.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        return sent < 0 ? errno : 0
    }

    /// Connect to a peer that announced itself. The link arrives through `onLink`.
    @discardableResult
    public func connect(to peer: DeviceIdentity, host: String) -> EventLoopFuture<Void> {
        guard let port = peer.tcpPort else {
            return group.next().makeFailedFuture(ProtocolError("peer did not send tcpPort"))
        }

        return ClientBootstrap(group: group)
            .connectTimeout(.seconds(5))
            .connect(host: host, port: Int(port))
            .flatMapThrowing { channel in
                try self.secureOutgoing(channel, peer: peer, host: host)
            }
    }

    /// Connects to a peer that announced itself over UDP, unless we already have a link to it.
    /// Peers announce every few seconds, and reconnecting each time would drop the working link.
    @discardableResult
    public func handleAnnouncement(_ peer: DeviceIdentity, host: String) -> Bool {
        guard peer.deviceId != ownDeviceId, !isConnected(peer.deviceId) else { return false }

        connect(to: peer, host: host)

        return true
    }

    func currentIdentity() -> DeviceIdentity {
        var identity = identityProvider()
        identity.tcpPort = tcpPort

        return identity
    }

    var ownDeviceId: String { identityProvider().deviceId }

    // MARK: Setup

    private func bindTCP() throws -> Channel {
        var lastError: Error = ProtocolError("no free TCP port in \(tcpPorts)")

        for port in tcpPorts {
            do {
                return try ServerBootstrap(group: group)
                    .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                    .childChannelInitializer { channel in
                        channel.pipeline.addHandler(PlainIdentityHandler(link: self))
                    }
                    .bind(host: "0.0.0.0", port: Int(port))
                    .wait()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    /// We opened the connection: send our identity in plain text, then act as TLS server.
    private func secureOutgoing(_ channel: Channel, peer: DeviceIdentity, host: String) throws {
        channel.eventLoop.assertInEventLoop()

        let data = try currentIdentity().toPacket().serialize()
        channel.writeAndFlush(channel.allocator.buffer(bytes: data), promise: nil)

        let box = PeerCertificateBox()
        let tls = NIOSSLServerHandler(context: serverContext, customVerificationCallback: box.verify)
        try addSecureHandlers(channel, tls: tls, box: box, plainIdentity: peer, host: host, isOutgoing: true)
    }

    /// The peer opened the connection and sent its identity: act as TLS client.
    func secureIncoming(_ channel: Channel, plainIdentity: DeviceIdentity) throws {
        let box = PeerCertificateBox()
        let tls = try NIOSSLClientHandler(context: clientContext, serverHostname: nil, customVerificationCallback: box.verify)
        let host = channel.remoteAddress?.ipAddress ?? ""
        try addSecureHandlers(channel, tls: tls, box: box, plainIdentity: plainIdentity, host: host, isOutgoing: false)
    }

    private func addSecureHandlers(
        _ channel: Channel,
        tls: ChannelHandler,
        box: PeerCertificateBox,
        plainIdentity: DeviceIdentity,
        host: String,
        isOutgoing: Bool
    ) throws {
        let handler = LinkHandler(link: self, box: box, plainIdentity: plainIdentity, host: host, isOutgoing: isOutgoing)
        let pipeline = channel.pipeline.syncOperations

        try pipeline.addHandler(tls, position: .first)
        try pipeline.addHandler(ByteToMessageHandler(LineDecoder()))
        try pipeline.addHandler(handler)
    }

    func checkCertificate(_ der: [UInt8], deviceId: String) throws {
        guard DeviceCertificate.commonName(ofDER: der) == deviceId else {
            throw ProtocolError("certificate does not match device id")
        }

        if let trusted = trustStore.certificate(for: deviceId), trusted != der {
            throw ProtocolError("certificate changed for a paired device")
        }
    }

    func linkReady(_ link: DeviceLink) {
        onLink(link)
    }
}

// MARK: - Handlers

/// Captures the peer's certificate during the handshake. Trust is checked after it.
final class PeerCertificateBox {
    private var verified: NIOSSLCertificate?

    func verify(_ chain: [NIOSSLCertificate], _ promise: EventLoopPromise<NIOSSLVerificationResult>) {
        verified = chain.first
        promise.succeed(chain.isEmpty ? .failed : .certificateVerified)
    }

    /// The peer's certificate once the handshake is done. A resumed session skips `verify`, so it then comes from the session.
    func certificate(_ context: ChannelHandlerContext) -> NIOSSLCertificate? {
        verified ?? (try? context.pipeline.syncOperations.nioSSL_peerCertificate())
    }
}

/// Splits incoming bytes into lines.
struct LineDecoder: ByteToMessageDecoder {
    typealias InboundOut = ByteBuffer

    mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        let view = buffer.readableBytesView
        guard let newline = view.firstIndex(of: 0x0A) else {
            if buffer.readableBytes > 16 * 1024 * 1024 { throw ProtocolError("line too long") }
            return .needMoreData
        }

        let line = buffer.readSlice(length: newline - view.startIndex)!
        buffer.moveReaderIndex(forwardBy: 1)
        context.fireChannelRead(wrapInboundOut(line))

        return .continue
    }

    mutating func decodeLast(context: ChannelHandlerContext, buffer: inout ByteBuffer, seenEOF: Bool) throws -> DecodingState {
        try decode(context: context, buffer: &buffer)
    }
}

/// Reads the plain-text identity of an incoming connection, then hands over to TLS.
final class PlainIdentityHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private unowned let link: LanLink
    private var buffer: ByteBuffer?

    init(link: LanLink) {
        self.link = link
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        if buffer == nil {
            buffer = chunk
        } else {
            buffer!.writeBuffer(&chunk)
        }

        guard let bytes = buffer?.readableBytesView, let newline = bytes.firstIndex(of: 0x0A) else {
            if (buffer?.readableBytes ?? 0) > 64 * 1024 { context.close(promise: nil) }
            return
        }

        do {
            let line = Array(bytes[bytes.startIndex..<newline])
            let identity = try DeviceIdentity(packet: try NetworkPacket.parse(Data(line)))
            guard identity.deviceId != link.ownDeviceId else { throw ProtocolError("connected to ourselves") }

            context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
            try link.secureIncoming(context.channel, plainIdentity: identity)
        } catch {
            context.close(promise: nil)
        }
    }
}

/// Runs the encrypted part: checks the certificate, swaps v8 identities, then carries packets.
final class LinkHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private enum State {
        case handshaking
        case awaitingIdentity
        case open(DeviceLink)
        case closed
    }

    private unowned let link: LanLink
    private let box: PeerCertificateBox
    private let plainIdentity: DeviceIdentity
    private let host: String
    private let isOutgoing: Bool
    private var state = State.handshaking
    private var certificateDER: [UInt8] = []
    private var publicKeyDER: [UInt8] = []

    init(link: LanLink, box: PeerCertificateBox, plainIdentity: DeviceIdentity, host: String, isOutgoing: Bool) {
        self.link = link
        self.box = box
        self.plainIdentity = plainIdentity
        self.host = host
        self.isOutgoing = isOutgoing
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let tlsEvent = event as? TLSUserEvent, case .handshakeCompleted = tlsEvent else {
            context.fireUserInboundEventTriggered(event)
            return
        }

        do {
            guard let peer = box.certificate(context) else { throw ProtocolError("peer sent no certificate") }

            certificateDER = try peer.toDERBytes()
            publicKeyDER = try peer.extractPublicKey().toSPKIBytes()
            try link.checkCertificate(certificateDER, deviceId: plainIdentity.deviceId)

            if plainIdentity.protocolVersion >= 8 {
                let data = try link.currentIdentity().toPacket().serialize()
                context.writeAndFlush(wrapOutbound(context, data), promise: nil)
                state = .awaitingIdentity
            } else {
                open(context, identity: plainIdentity)
            }
        } catch {
            fail(context)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let line = unwrapInboundIn(data)
        guard line.readableBytes > 0, let packet = try? NetworkPacket.parse(Data(line.readableBytesView)) else { return }

        switch state {
        case .awaitingIdentity:
            guard let identity = try? DeviceIdentity(packet: packet), identity.deviceId == plainIdentity.deviceId else {
                fail(context)
                return
            }
            open(context, identity: identity)
        case .open(let deviceLink):
            deviceLink.deliver(packet)
        case .handshaking, .closed:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if case .open(let deviceLink) = state { deviceLink.closed() }
        state = .closed
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if case .open(let deviceLink) = state { deviceLink.record("read failed: \(error)") }
        context.close(promise: nil)
    }

    private func open(_ context: ChannelHandlerContext, identity: DeviceIdentity) {
        let deviceLink = DeviceLink(
            identity: identity,
            certificateDER: certificateDER,
            publicKeyDER: publicKeyDER,
            host: host,
            isOutgoing: isOutgoing,
            channel: context.channel
        )
        state = .open(deviceLink)
        link.linkReady(deviceLink)
    }

    private func fail(_ context: ChannelHandlerContext) {
        state = .closed
        context.close(promise: nil)
    }

    private func wrapOutbound(_ context: ChannelHandlerContext, _ data: Data) -> NIOAny {
        NIOAny(context.channel.allocator.buffer(bytes: data))
    }
}

/// Hears identity broadcasts and connects to the sender.
final class DiscoveryHandler: ChannelInboundHandler {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>

    private unowned let link: LanLink

    init(link: LanLink) {
        self.link = link
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let envelope = unwrapInboundIn(data)

        guard let packet = try? NetworkPacket.parse(Data(envelope.data.readableBytesView)),
              let identity = try? DeviceIdentity(packet: packet),
              let host = envelope.remoteAddress.ipAddress
        else { return }

        link.handleAnnouncement(identity, host: host)
    }
}
