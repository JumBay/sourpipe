import Combine
import Foundation
import Network

/// Whether the device has a network at all. A service may still be out of reach.
@MainActor
final class NetworkStatus: ObservableObject {
    static let shared = NetworkStatus()

    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    private init() {
        #if DEBUG
        if OfflineTest.isOn {
            URLProtocol.registerClass(OfflineTest.self)
            isOnline = false
            return
        }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != isOnline else { return }
                self.isOnline = isOnline
            }
        }
        monitor.start(queue: DispatchQueue(label: "SourPipe.Network"))
    }
}

#if DEBUG
/// `-testOffline YES`: a simulator shares the Mac's network, so this cuts the app's own requests.
final class OfflineTest: URLProtocol {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "testOffline") }

    /// Sessions with a configuration of their own do not see registered protocols.
    static func apply(to configuration: URLSessionConfiguration) {
        if isOn { configuration.protocolClasses = [OfflineTest.self] }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.isFileURL == false }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
#endif
