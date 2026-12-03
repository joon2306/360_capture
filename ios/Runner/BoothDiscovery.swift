import Darwin
import Foundation

/// Finds the Fotoshare server on the booth network by Bonjour, matching the
/// paired serverId in the TXT record (CAP-27). Same approach as the Saver.
final class BoothDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  private var browser: NetServiceBrowser?
  private var discoveryResult: ((String?) -> Void)?
  private var expectedServerId: String?
  private var resolvingServices: [NetService] = []

  func discover(serverId: String, completion: @escaping (String?) -> Void) {
    DispatchQueue.main.async {
      guard self.discoveryResult == nil else {
        completion(nil)
        return
      }
      self.expectedServerId = serverId
      self.discoveryResult = completion
      let netBrowser = NetServiceBrowser()
      netBrowser.delegate = self
      self.browser = netBrowser
      netBrowser.searchForServices(ofType: "_fotoshare._tcp.", inDomain: "local.")
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak netBrowser] in
        guard let self, let netBrowser, self.browser === netBrowser else { return }
        self.finish(nil)
      }
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard self.browser === browser else { return }
    resolvingServices.append(service)
    service.delegate = self
    service.resolve(withTimeout: 4)
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard resolvingServices.contains(where: { $0 === sender }),
          let txt = sender.txtRecordData(),
          let id = NetService.dictionary(fromTXTRecord: txt)["id"],
          let expectedServerId, String(data: id, encoding: .utf8) == expectedServerId,
          let addresses = sender.addresses else { return }
    for address in addresses {
      let ip = address.withUnsafeBytes { raw -> String? in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(base, socklen_t(address.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return status == 0 ? String(cString: host) : nil
      }
      if let ip, !ip.contains(":"), sender.port > 0 {
        finish("http://\(ip):\(sender.port)")
        return
      }
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    if self.browser === browser { finish(nil) }
  }

  private func finish(_ address: String?) {
    let result = discoveryResult
    discoveryResult = nil
    expectedServerId = nil
    let activeBrowser = browser
    browser = nil
    activeBrowser?.stop()
    for service in resolvingServices { service.stop() }
    resolvingServices.removeAll()
    result?(address)
  }
}
