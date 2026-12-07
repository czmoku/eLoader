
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
    }

    private func authenticate(appleID: String, password: String) async throws -> AuthSession {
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
        "https://anisette.lillq.me",
    ].compactMap(URL.init(string:))

    private static let anisetteServerKey = "Loader.anisetteServer"

    @Published var anisetteServer: String = UserDefaults.standard.string(forKey: AppleAuth.anisetteServerKey) ?? "" {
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

    private func fetchAnisetteData() async throws -> AnisetteData {
        if UserDefaults.standard.string(forKey: "Loader.anisetteMode") != "mac-remote" {
            try? keychain.delete(forKey: Key.anisetteAdiBlob)
            try? keychain.delete(forKey: Key.anisetteIdentifier)
            UserDefaults.standard.set("mac-remote", forKey: "Loader.anisetteMode")
        }

        var headers = AnisetteRequestHeaders()
        headers.clientInfo = Self.clientInfo

        var (anisetteData, newAdiBlob) = try await AnisetteDataManager.shared.fetchAnisetteDataWithFailover(
            servers: serversToUse,
            identifier: try resolveAnisetteIdentifier(),
            existingAdiBlob: try keychain.data(forKey: Key.anisetteAdiBlob),
            headers: headers
        )
        if let newAdiBlob {
            try keychain.setData(newAdiBlob, forKey: Key.anisetteAdiBlob)
        }
        anisetteData.clientInfo = Self.sanitizeClientInfo(anisetteData.clientInfo)
        return anisetteData
    }

    private func resolveAnisetteIdentifier() throws -> UUID {
        if let stored = try keychain.string(forKey: Key.anisetteIdentifier),
           let parsed = UUID(uuidString: stored) {
            return parsed
        }
        let generated = UUID()
        try keychain.setString(generated.uuidString, forKey: Key.anisetteIdentifier)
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
