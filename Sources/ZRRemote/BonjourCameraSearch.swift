import Foundation

/// One passive Bonjour browse for `_ptp._tcp`, which a Z body advertises when it has joined the
/// same network as this Mac (a router or a phone's hotspot). It only listens: nothing is sent to
/// any camera.
///
/// The browser is created, started and serviced on the main thread: a `NetServiceBrowser` made on
/// a Swift concurrency thread is tied to that thread's run loop, which never runs, so it would
/// never report anything. The output is one `FoundCamera` per private IPv4 address, in the order
/// the services were found.
@MainActor
final class BonjourCameraSearch: NSObject {
    private let browser = NetServiceBrowser()
    private let log: (String) -> Void
    private var services: [String: (service: NetService, cameras: [FoundCamera])] = [:]
    private var order: [String] = []
    private var continuation: CheckedContinuation<[FoundCamera], Never>?

    private init(log: @escaping (String) -> Void) {
        self.log = log
    }

    /// Browses for `timeout`, resolving each service it finds for at most one second.
    static func run(timeout: Duration, log: @escaping (String) -> Void) async -> [FoundCamera] {
        await BonjourCameraSearch(log: log).browse(timeout: timeout)
    }

    private func browse(timeout: Duration) async -> [FoundCamera] {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            browser.delegate = self
            browser.searchForServices(ofType: "_ptp._tcp.", inDomain: "local.")
            Task { @MainActor [self] in
                try? await Task.sleep(for: timeout)
                finish()
            }
        }
    }

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        browser.stop()
        browser.delegate = nil
        for entry in services.values {
            entry.service.stop()
            entry.service.delegate = nil
        }
        var seen = Set<String>()
        let cameras = order.flatMap { services[$0]?.cameras ?? [] }.filter { seen.insert($0.ip).inserted }
        services.removeAll()
        order.removeAll()
        continuation.resume(returning: cameras)
    }

    fileprivate func found(_ service: NetService) {
        guard continuation != nil, services[service.name] == nil else { return }
        services[service.name] = (service, [])
        order.append(service.name)
        service.delegate = self
        service.resolve(withTimeout: 1.0)
    }

    fileprivate func resolved(_ service: NetService) {
        guard continuation != nil, services[service.name] != nil else { return }
        services[service.name]?.cameras = (service.addresses ?? []).compactMap(Self.privateIPv4).map {
            FoundCamera(ip: $0, name: service.name)
        }
    }

    fileprivate func removed(_ service: NetService) {
        guard continuation != nil, let entry = services.removeValue(forKey: service.name) else { return }
        entry.service.stop()
        entry.service.delegate = nil
        order.removeAll { $0 == service.name }
    }

    fileprivate func searchFailed(_ error: [String: NSNumber]) {
        log("bonjour: search failed \(error)")
        finish()
    }

    /// The numeric IPv4 address in a resolved socket address, if it is a private (LAN) address.
    private static func privateIPv4(_ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard raw.count >= MemoryLayout<sockaddr_in>.size, let base = raw.baseAddress else {
                return nil
            }
            let address = base.assumingMemoryBound(to: sockaddr.self)
            guard address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    address, socklen_t(raw.count), &host, socklen_t(host.count), nil, 0,
                    NI_NUMERICHOST) == 0
            else { return nil }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return isPrivateIPv4(ip) ? ip : nil
        }
    }
}

// The browser and services were scheduled on the main run loop, so their callbacks arrive there.
extension BonjourCameraSearch: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
    ) {
        MainActor.assumeIsolated { found(service) }
    }

    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool
    ) {
        MainActor.assumeIsolated { removed(service) }
    }

    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]
    ) {
        MainActor.assumeIsolated { searchFailed(errorDict) }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { resolved(sender) }
    }
}

/// 10/8, 172.16/12 and 192.168/16, plus 169.254/16 (link-local, used by a camera's own hotspot
/// when DHCP has not answered).
func isPrivateIPv4(_ address: String) -> Bool {
    let parts = address.split(separator: ".").compactMap { UInt8($0) }
    guard parts.count == 4 else { return false }
    switch (parts[0], parts[1]) {
    case (10, _): return true
    case (172, 16...31): return true
    case (192, 168): return true
    case (169, 254): return true
    default: return false
    }
}
