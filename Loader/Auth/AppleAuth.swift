
import Foundation
import SideSign
import AnisetteKit

@MainActor
final class AppleAuth: ObservableObject {
    @Published var account: Account?
    @Published var team: Team?
    @Published var session: Session?
    @Published var isSignedIn: Bool = false

    var twoFactorCodeProvider: (@Sendable () async -> String?)?

    static let defaultXcodeVersion = "26.0 (26A242)"

    private enum Key {
        static let appleID = "appleID"
        static let password = "password"
        static let anisetteIdentifier = "anisetteIdentifier"
        static let anisetteAdiBlob = "anisetteAdiBlob"
    }

    private let keychain = KeychainStore()

    func signIn(appleID: String, password: String) async throws {
        let authSession = try await authenticate(appleID: appleID, password: password)
        let selectedTeam = try await selectTeam(for: authSession.account, session: authSession.session)

        account = authSession.account
        session = authSession.session
        team = selectedTeam
        isSignedIn = true

        try keychain.setString(appleID, forKey: Key.appleID)
        try keychain.setString(password, forKey: Key.password)
    }

    @discardableResult
    func restoreSession() async throws -> Bool {
        guard let appleID = try keychain.string(forKey: Key.appleID),
              let password = try keychain.string(forKey: Key.password) else {
            return false
        }
        try await signIn(appleID: appleID, password: password)
        return true
    }

    var hasStoredCredentials: Bool {
        ((try? keychain.string(forKey: Key.appleID)) ?? nil) != nil
    }

    func signOut() {
        account = nil
        team = nil
        session = nil
        isSignedIn = false
        try? keychain.delete(forKey: Key.appleID)
        try? keychain.delete(forKey: Key.password)
        try? resetAnisetteIdentity()
    }

    /// Apple refuses this anisette identity: "possible environment mismatch" (-29004),
    /// or it was provisioned under other client info (-22410).
    private static let identityRejectedCodes: Set<Int> = [-29004, -22410]
    /// "Account information was entered incorrectly": a wrong Apple ID, but also reported for stale identities.
    private static let accountInfoIncorrectCode = -20970
    private static let maxIdentityAttempts = 4

    /// Apple turns down some freshly provisioned identities, so a refused one is
    /// discarded and replaced instead of being reused forever.
    private func authenticate(appleID: String, password: String) async throws -> AuthSession {
        var attempt = 1
        var didRetryAccountInfo = false
        while true {
            do {
                return try await authenticateOnce(appleID: appleID, password: password)
            } catch ServerError.underlyingError(let code, _) where Self.identityRejectedCodes.contains(code) {
                print("[AppleAuth] Apple refused the anisette identity (\(code)), attempt \(attempt)")
                try resetAnisetteIdentity()
                guard attempt < Self.maxIdentityAttempts else {
                    throw ServerError.underlyingError(
                        code: code,
                        message: "Apple rejected \(attempt) device identities in a row. Wait a while or pick another anisette server, then try again."
                    )
                }
                attempt += 1
            } catch ServerError.underlyingError(let code, _)
                where code == Self.accountInfoIncorrectCode && !didRetryAccountInfo {
                print("[AppleAuth] Got \(code), retrying once with a new anisette identity")
                didRetryAccountInfo = true
                try resetAnisetteIdentity()
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func resetAnisetteIdentity() throws {
        for server in Set(Self.anisetteServers + serversToUse) {
            try resetAnisetteIdentity(for: server)
        }
    }

    private func resetAnisetteIdentity(for server: URL) throws {
        AnisetteDataManager.shared.clearCache()
        try keychain.delete(forKey: Self.key(Key.anisetteAdiBlob, for: server))
        try keychain.delete(forKey: Self.key(Key.anisetteIdentifier, for: server))
    }

    /// An identity only works on the server that provisioned it.
    private static func key(_ key: String, for server: URL) -> String {
        "\(key)|\(server.absoluteString)"
    }

    private func authenticateOnce(appleID: String, password: String) async throws -> AuthSession {
        let anisetteData = try await fetchAnisetteData()
        return try await DeveloperPortal.shared.authenticate(
            appleID: appleID,
            password: password,
            anisetteData: anisetteData,
            xcodeVersion: Self.defaultXcodeVersion,
            verificationHandler: makeVerificationHandler()
        )
    }

    private func makeVerificationHandler() -> DeveloperPortal.VerificationHandler? {
        guard let provider = twoFactorCodeProvider else { return nil }
        return { request in
            switch request {
            case .selectDeliveryMethod:
                return .requestTrustedDevice
            case .trustedDevice, .sms, .voice:
                guard let code = await provider(), !code.isEmpty else {
                    throw DeveloperPortalError.userCancelled
                }
                return .verificationCode(code)
            }
        }
    }

    static let anisetteServers = [
        "https://new.ani.sidestore.io",
        "https://mac-ani.jkcoxson.com",
        "https://ani.iloader.app",
    ].compactMap(URL.init(string:))

    private static let anisetteServerKey = "Loader.anisetteServer"

    private static func savedAnisetteServer() -> String {
        let saved = UserDefaults.standard.string(forKey: anisetteServerKey) ?? ""
        // Shut down for good; fall back to Automatic if it was selected.
        return URL(string: saved)?.host == "anisette.lillq.me" ? "" : saved
    }

    @Published var anisetteServer: String = AppleAuth.savedAnisetteServer() {
        didSet { UserDefaults.standard.set(anisetteServer, forKey: Self.anisetteServerKey) }
    }

    private var serversToUse: [URL] {
        let trimmed = anisetteServer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true {
            return [url]
        }
        return Self.anisetteServers
    }

    static let clientInfo = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"

    static func sanitizeClientInfo(_ value: String) -> String {
        value.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
    }

    private static let anisetteMode = "mac-remote-per-server-srl"

    /// Anisette servers report serial "0", which Apple now answers with -29004 (environment mismatch).
    static let fallbackSerialNumber = "C02000000000"

    static func sanitizeSerialNumber(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == "0" ? fallbackSerialNumber : trimmed
    }

    private func fetchAnisetteData() async throws -> AnisetteData {
        // Older identities were shared between servers or provisioned with serial "0"; drop them.
        if UserDefaults.standard.string(forKey: "Loader.anisetteMode") != Self.anisetteMode {
            try? keychain.delete(forKey: Key.anisetteAdiBlob)
            try? keychain.delete(forKey: Key.anisetteIdentifier)
            try? resetAnisetteIdentity()
            UserDefaults.standard.set(Self.anisetteMode, forKey: "Loader.anisetteMode")
        }

        var lastError: Error = DeveloperPortalError.invalidAnisetteData(cause: "No anisette server available.")
        for server in serversToUse {
            do {
                return try await fetchAnisetteData(from: server)
            } catch {
                print("[AppleAuth] \(server.absoluteString) failed: \(error.localizedDescription)")
                lastError = error
            }
        }
        throw lastError
    }

    private func fetchAnisetteData(from server: URL) async throws -> AnisetteData {
        do {
            return try await requestAnisetteData(from: server)
        } catch where error.localizedDescription.contains("-45061") {
            print("[AppleAuth] \(server.absoluteString) no longer accepts the saved identity, making a new one")
            try resetAnisetteIdentity(for: server)
            return try await requestAnisetteData(from: server)
        }
    }

    private func requestAnisetteData(from server: URL) async throws -> AnisetteData {
        var headers = AnisetteRequestHeaders()
        headers.clientInfo = Self.clientInfo
        // Apple remembers the serial an identity was provisioned with and answers -29004 when
        // login sends a different one, so provisioning has to use the same serial as GrandSlam.
        headers.serialNumber = Self.fallbackSerialNumber

        let blobKey = Self.key(Key.anisetteAdiBlob, for: server)
        let existingBlob = try keychain.data(forKey: blobKey)
        print("[AppleAuth] \(server.absoluteString): \(existingBlob == nil ? "new" : "saved") anisette identity")
        var (anisetteData, newAdiBlob) = try await AnisetteDataManager.shared.fetchAnisetteData(
            mode: .remote(server: server),
            identifier: try resolveAnisetteIdentifier(for: server),
            existingAdiBlob: existingBlob,
            headers: headers
        )
        if let newAdiBlob {
            try keychain.setData(newAdiBlob, forKey: blobKey)
        }
        anisetteData.clientInfo = Self.sanitizeClientInfo(anisetteData.clientInfo)
        anisetteData.serialNumber = Self.sanitizeSerialNumber(anisetteData.serialNumber)
        return anisetteData
    }

    private func resolveAnisetteIdentifier(for server: URL) throws -> UUID {
        let identifierKey = Self.key(Key.anisetteIdentifier, for: server)
        if let stored = try keychain.string(forKey: identifierKey),
           let parsed = UUID(uuidString: stored) {
            return parsed
        }
        let generated = UUID()
        try keychain.setString(generated.uuidString, forKey: identifierKey)
        return generated
    }

    private func selectTeam(for account: Account, session: Session) async throws -> Team {
        let teams = try await DeveloperPortal.shared.fetchTeams(for: account, session: session)
        guard !teams.isEmpty else {
            throw DeveloperPortalError.noTeams
        }
        return teams.first(where: { $0.type == .free })
            ?? teams.first(where: { $0.type == .individual })
            ?? teams[0]
    }
}
