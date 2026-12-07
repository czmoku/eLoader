import Foundation
import Combine
import UIKit
import Minimuxer
import MinimuxerCommon

@MainActor
final class DeviceConnection: ObservableObject {
    static let shared = DeviceConnection()

    static let tunnelPeerIP = "10.7.0.1"

    private static let localDevVPNSchemeURL = URL(string: "localdevvpn://")!
    private static let localDevVPNEnableURL = URL(string: "localdevvpn://enable?scheme=eloader")!
    private static let localDevVPNAppStoreURL = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!

    @Published private(set) var hasPairingFile: Bool
    @Published private(set) var isVPNConnected = false
    @Published private(set) var isReady = false
    @Published var lastError: String?

    var minimuxer: any MinimuxerFacade { Minimuxer.shared }

    private var tunnelIfaceIp: String?
    private var tunnelIfaceSubnetMask: String?
    private var tunnelPeerIp: String?
    private var tunnelPeerSubnetMask: String?
    private var tunnelPeerReachable = false
    private var overrideTunnelPeerIp = ""
    private var overrideTunnelPeerReachable = false
    private var remoteReachable = false

    private let pairingFile = StoredPairingFile.shared

    init() {
        hasPairingFile = pairingFile.exists
    }

    func importPairingFile(from url: URL) throws {
        try pairingFile.importFromFile(at: url)
        hasPairingFile = true
        lastError = nil
    }

    func start() async {
        do {
            let contents = try pairingFile.contents()
            loadCachedRemotePairingPort()
            #if targetEnvironment(simulator)
            applyMinimuxerParams()
            await bindConnectionConfig()
            await Minimuxer.shared.network.start()
            #else
            if pairingFile.savedProtocol == .rppairing,
               let discovered = await resolveDiscoveredRemotePairingPortThrottled() {
                remotePairingPortCache = discovered
            }
            applyMinimuxerParams()
            await bindConnectionConfig()
            try await Minimuxer.shared.core.start(
                pairingFile: contents,
                mountPath: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].absoluteString,
                preferred: pairingFile.savedProtocol
            )
            #endif
            print("[DeviceConnection] minimuxer started (protocol: \(String(describing: pairingFile.savedProtocol)), port: \(remotePairingPortCache))")
            startError = nil
            lastError = nil
        } catch {
            print("[DeviceConnection] minimuxer start FAILED: \(error)")
            startError = "Minimuxer start: \(error.localizedDescription)"
            lastError = startError
        }
    }

    private var startError: String?

    func refreshStatus() async {
        let hasVpnTunnel = Minimuxer.shared.network.activeInterfaces.contains { info in
            info.name.lowercased().hasPrefix("utun") && info.ip.hasPrefix("10.7.")
        }
        let targetIp = tunnelPeerIp ?? Self.tunnelPeerIP
        isVPNConnected = hasVpnTunnel
            || Minimuxer.shared.core.testDeviceConnection(ifaddr: targetIp, timeout: 200)

        var result = await Minimuxer.shared.core.isReady(withNetworkCheck: true)

        if case .failure(let error) = result, case .pairingNotLoaded = error, pairingFile.exists {
            await start()
            result = await Minimuxer.shared.core.isReady(withNetworkCheck: true)
        }

        if case .failure(let error) = result,
           pairingFile.savedProtocol == .rppairing,
           isRetriableReadinessError(error),
           let newPort = await resolveDiscoveredRemotePairingPortThrottled(),
           newPort != remotePairingPortCache {
            print("[DeviceConnection] Readiness failed, updating RemotePairing port \(remotePairingPortCache) -> \(newPort) and retrying...")
            remotePairingPortCache = newPort
            minimuxer.set(MinimuxerParams(remotePairingPort: newPort))
            result = await Minimuxer.shared.core.isReady(withNetworkCheck: true)
        }

        switch result {
        case .success(let ready):
            isReady = ready
            if ready { lastError = nil }
        case .failure(let error):
            isReady = false
            print("[DeviceConnection] not ready: \(error)")
            lastError = startError ?? error.localizedDescription
        }
    }

    func openLocalDevVPN() {
        guard UIApplication.shared.canOpenURL(Self.localDevVPNSchemeURL) else {
            UIApplication.shared.open(Self.localDevVPNAppStoreURL, options: [:]) { _ in }
            return
        }
        UIApplication.shared.open(Self.localDevVPNEnableURL, options: [:]) { _ in }
    }

    private static let lastDiscoveredPortKey = "Loader.RemotePairing.lastDiscoveredPort"

    private static let bonjourDiscoveryTimeout: TimeInterval = 2.0

    private static let portResolveThrottleInterval: TimeInterval = 5.0

    private var remotePairingPortCache: UInt16 = MinimuxerConstants.remotePairingPort

    private var lastRemotePairingPortResolveTime = Date.distantPast
    private var activeRemotePairingPortResolveTask: Task<UInt16?, Never>?

    private func loadCachedRemotePairingPort() {
        let lastDiscovered = UserDefaults.standard.integer(forKey: Self.lastDiscoveredPortKey)
        if lastDiscovered > 0 && lastDiscovered <= 65535 {
            remotePairingPortCache = UInt16(lastDiscovered)
        }
    }

    private func applyMinimuxerParams() {
        minimuxer.set(MinimuxerParams(
            backend: .idevice,
            remotePairingPort: remotePairingPortCache,
            deviceProbeTimeout: MinimuxerConstants.defaultTCPProbeTimeoutMs
        ))
    }

    private func resolveDiscoveredRemotePairingPort() async -> UInt16? {
        guard let resolved = await BonjourDiscovery.resolveFirstService(
            ofType: MinimuxerConstants.remotePairingDaemonServiceType,
            timeout: Self.bonjourDiscoveryTimeout,
            isPreferredCandidate: { res in
                res.interfaces.contains { $0.name == "lo0" || $0.name.hasPrefix("lo") }
            }
        ) else {
            return nil
        }
        print("[DeviceConnection] Discovered RemotePairing port via Bonjour: \(resolved.port)")
        UserDefaults.standard.set(Int(resolved.port), forKey: Self.lastDiscoveredPortKey)
        return resolved.port
    }

    private func resolveDiscoveredRemotePairingPortThrottled() async -> UInt16? {
        let now = Date()
        guard now.timeIntervalSince(lastRemotePairingPortResolveTime) > Self.portResolveThrottleInterval else {
            return nil
        }

        if let inFlight = activeRemotePairingPortResolveTask {
            return await inFlight.value
        }

        let task = Task<UInt16?, Never> {
            defer {
                activeRemotePairingPortResolveTask = nil
                lastRemotePairingPortResolveTime = Date()
            }
            return await resolveDiscoveredRemotePairingPort()
        }
        activeRemotePairingPortResolveTask = task
        return await task.value
    }

    private func isRetriableReadinessError(_ error: Error) -> Bool {
        guard let minErr = error as? MinimuxerError else { return true }
        switch minErr {
        case .noDevice, .notReachable:
            return true
        default:
            return false
        }
    }

    private func bindConnectionConfig() async {
        await Minimuxer.shared.core.bindConnectionConfig(
            ConnectionConfigBinding(
                setTunnelIfaceIp: { value in Task { @MainActor in self.tunnelIfaceIp = value } },
                setTunnelPeerIp: { value in Task { @MainActor in self.tunnelPeerIp = value } },
                setTunnelPeerSubnetMask: { value in Task { @MainActor in self.tunnelPeerSubnetMask = value } },
                setTunnelPeerReachable: { value in Task { @MainActor in self.tunnelPeerReachable = value } },
                setTunnelIfaceSubnetMask: { value in Task { @MainActor in self.tunnelIfaceSubnetMask = value } },
                getRemoteServerIp: { DeviceConnection.tunnelPeerIP },
                setRemoteReachable: { value in Task { @MainActor in self.remoteReachable = value } },
                getOverrideTunnelPeerIp: { "" },
                setOverrideTunnelPeerReachable: { value in Task { @MainActor in self.overrideTunnelPeerReachable = value } },
                getConnectionMode: { .localVPN }
            )
        )
    }
}
