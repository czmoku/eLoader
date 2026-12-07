import Foundation
import Network

enum BonjourDiscovery {
    static func resolveFirstService(
        ofType rawType: String,
        timeout: TimeInterval = 2.0,
        isPreferredCandidate: ((NWBrowser.Result) -> Bool)? = nil
    ) async -> (host: String, port: UInt16)? {
        let typeWithoutDot = rawType.hasSuffix(".") ? String(rawType.dropLast()) : rawType
        let descriptor = NWBrowser.Descriptor.bonjour(type: typeWithoutDot, domain: nil)
        let parameters = typeWithoutDot.contains("_tcp") ? NWParameters.tcp : NWParameters.udp
        parameters.includePeerToPeer = true

        print("[BonjourDiscovery] resolveFirstService: starting NWBrowser for type='\(typeWithoutDot)' (timeout: \(timeout)s)")
        let browser = NWBrowser(for: descriptor, using: parameters)

        return await withCheckedContinuation { (continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>) in
            let resolver = OneShotResolver(continuation: continuation)
            resolver.setBrowser(browser)

            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                print("[BonjourDiscovery] resolveFirstService: timeout reached after \(timeout)s")
                resolver.resumeOnce(nil)
            }

            browser.browseResultsChangedHandler = { results, _ in
                print("[BonjourDiscovery] resolveFirstService: received \(results.count) results")

                let matched = results.filter { res in
                    guard case .service = res.endpoint else { return false }
                    return true
                }

                let preferred = isPreferredCandidate.flatMap { predicate in
                    matched.first(where: predicate)
                }

                guard let selectedTarget = preferred ?? matched.first,
                      case .service(let name, _, _, _) = selectedTarget.endpoint else {
                    print("[BonjourDiscovery] resolveFirstService: no candidate found")
                    return
                }

                print("[BonjourDiscovery] resolveFirstService: matched service '\(name)', initiating NWConnection")
                let conn = NWConnection(to: selectedTarget.endpoint, using: parameters)
                resolver.setActiveConnection(conn)

                conn.pathUpdateHandler = { path in
                    if path.status == .satisfied, let remote = path.remoteEndpoint {
                        var resolvedHost = ""
                        var portVal: UInt16 = 0

                        switch remote {
                        case .hostPort(let host, let port):
                            resolvedHost = "\(host)".strippingInterfaceScope
                            portVal = port.rawValue
                        case .service(let sName, _, let sDomain, _):
                            let cleanDomain = sDomain.isEmpty ? "local" : (sDomain.hasSuffix(".") ? String(sDomain.dropLast()) : sDomain)
                            resolvedHost = "\(sName).\(cleanDomain)"
                            if let localEndpoint = path.localEndpoint, case .hostPort(_, let p) = localEndpoint {
                                portVal = p.rawValue
                            }
                        default:
                            resolvedHost = name
                        }

                        guard portVal > 0 else { return }
                        let ips = resolveHostToIPs(resolvedHost)
                        let finalHost = ips.first ?? resolvedHost
                        print("[BonjourDiscovery] Auto-resolved '\(name)' via pathUpdate to \(finalHost):\(portVal)")
                        resolver.resumeOnce((host: finalHost, port: portVal))
                    }
                }

                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready, .waiting:
                        guard let remote = conn.currentPath?.remoteEndpoint else { return }
                        var resolvedHost = ""
                        var portVal: UInt16 = 0

                        switch remote {
                        case .hostPort(let host, let port):
                            resolvedHost = "\(host)".strippingInterfaceScope
                            portVal = port.rawValue
                        case .service(let sName, _, let sDomain, _):
                            let cleanDomain = sDomain.isEmpty ? "local" : (sDomain.hasSuffix(".") ? String(sDomain.dropLast()) : sDomain)
                            resolvedHost = "\(sName).\(cleanDomain)"
                            if let localEndpoint = conn.currentPath?.localEndpoint, case .hostPort(_, let p) = localEndpoint {
                                portVal = p.rawValue
                            }
                        default:
                            resolvedHost = name
                        }

                        guard portVal > 0 else { return }
                        let ips = resolveHostToIPs(resolvedHost)
                        let finalHost = ips.first ?? resolvedHost
                        print("[BonjourDiscovery] Auto-resolved '\(name)' to \(finalHost):\(portVal)")
                        resolver.resumeOnce((host: finalHost, port: portVal))

                    case .failed:
                        resolver.resumeOnce(nil)

                    default:
                        break
                    }
                }

                conn.start(queue: .global(qos: .userInitiated))
            }

            browser.stateUpdateHandler = { state in
                if case .failed = state {
                    print("[BonjourDiscovery] resolveFirstService: browser failed")
                    resolver.resumeOnce(nil)
                }
            }

            browser.start(queue: .global(qos: .userInitiated))
        }
    }

    private static func resolveHostToIPs(_ host: String) -> [String] {
        var addresses: [String] = []
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_DEFAULT

        var results: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, &hints, &results)
        if rc == 0, let firstAddr = results {
            var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
            while ptr != nil {
                if let addr = ptr?.pointee {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let saLen = socklen_t(addr.ai_addrlen)
                    let nameInfoResult = getnameinfo(
                        addr.ai_addr,
                        saLen,
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if nameInfoResult == 0 {
                        let ipStr = String(cString: hostname)
                        if !ipStr.isEmpty && !addresses.contains(ipStr) {
                            addresses.append(ipStr)
                        }
                    }
                }
                ptr = ptr?.pointee.ai_next
            }
            freeaddrinfo(results)
        }
        return addresses
    }
}

private final class OneShotResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var isResumed = false
    private var browser: NWBrowser?
    private var activeConnection: NWConnection?
    private var continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>?

    init(continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>) {
        self.continuation = continuation
    }

    func setBrowser(_ browser: NWBrowser) {
        lock.lock()
        self.browser = browser
        lock.unlock()
    }

    func setActiveConnection(_ connection: NWConnection) {
        lock.lock()
        self.activeConnection = connection
        lock.unlock()
    }

    func resumeOnce(_ result: (host: String, port: UInt16)?) {
        lock.lock()
        guard !isResumed else {
            lock.unlock()
            return
        }
        isResumed = true
        let continuation = self.continuation
        self.continuation = nil
        let browser = self.browser
        self.browser = nil
        let connection = self.activeConnection
        self.activeConnection = nil
        lock.unlock()

        browser?.cancel()
        connection?.cancel()
        continuation?.resume(returning: result)
    }
}

private extension String {
    var strippingInterfaceScope: String {
        if let percentIndex = self.firstIndex(of: "%") {
            return String(self[..<percentIndex])
        }
        return self
    }
}
