import Foundation
import OpenCineNikon

/// One passive Bonjour browse for `_ptp._tcp`, which a Z body advertises when it has joined the
/// same network as this Mac (a router or a phone's hotspot). It only listens: nothing is sent to
/// any camera.
///
/// This stands in for OpenCine's `NikonAppleDiscoverySources.bonjour`, which finds nothing on
/// macOS. That one creates its `NetServiceBrowser` inside an async function, so the browser is
/// created on a Swift concurrency thread and tied to that thread's run loop, which never runs.
/// mDNSResponder delivers the results but nobody reads them. Here the browser is created, started
/// and serviced on the main thread. The output is the same: one `DiscoveredCamera` per private
/// IPv4 address, in the order the services were found.
@MainActor
final class BonjourCameraSearch: NSObject {
    private let browser = NetServiceBrowser()
    private let log: (String) -> Void
    private var services: [String: (service: NetService, cameras: [DiscoveredCamera])] = [:]
    private var order: [String] = []
    private var continuation: CheckedContinuation<[DiscoveredCamera], Never>?

    private init(log: @escaping (String) -> Void) {
        self.log = log
    }

    /// Browses for `timeout`, resolving each service it finds for at most one second.
    static func run(timeout: Duration, log: @escaping (String) -> Void) async -> [DiscoveredCamera] {
        await BonjourCameraSearch(log: log).browse(timeout: timeout)
    }

    private func browse(timeout: Duration) async -> [DiscoveredCamera] {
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
            DiscoveredCamera(ip: $0, name: service.name, source: .bonjour)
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
            return CameraDiscovery.isPrivateIPv4(ip) ? ip : nil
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
