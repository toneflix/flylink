import FlyyLinkKit
import Foundation

/// The device never heard of the file: sending wasn't allowed or no payload port was free.
struct NotOffered: Error {
    let reason: Error?
}

extension Device {
    /// Offers a payload like `sendWithPayload`, but `completion` always runs exactly once, and with `NotOffered`
    /// when the packet never went out, where `sendWithPayload` only returns false.
    func offer(
        _ packet: NetworkPacket,
        size: Int64,
        source: FileHandle,
        onProgress: ((Int64) -> Void)? = nil,
        completion: @escaping (Error?) -> Void
    ) {
        let outcome = OfferOutcome(completion)
        let offered = sendWithPayload(packet, size: size, source: source, onProgress: onProgress) { outcome.finish($0) }

        outcome.returned(offered: offered)
    }
}

/// Holds back a completion that `sendWithPayload` calls before returning false, so it can be reported as `NotOffered`.
private final class OfferOutcome: @unchecked Sendable {
    private var completion: ((Error?) -> Void)?
    private var hasReturned = false
    private var early: Error??
    private let lock = NSLock()

    init(_ completion: @escaping (Error?) -> Void) {
        self.completion = completion
    }

    func finish(_ error: Error?) {
        let run = lock.withLock { () -> ((Error?) -> Void)? in
            guard hasReturned else {
                early = .some(error)
                return nil
            }

            defer { completion = nil }
            return completion
        }
        run?(error)
    }

    func returned(offered: Bool) {
        let (run, early) = lock.withLock { () -> (((Error?) -> Void)?, Error??) in
            hasReturned = true
            guard !offered || self.early != nil else { return (nil, nil) }

            defer { completion = nil }
            return (completion, self.early)
        }

        guard let run else { return }

        run(offered ? early ?? nil : NotOffered(reason: early ?? nil))
    }
}
