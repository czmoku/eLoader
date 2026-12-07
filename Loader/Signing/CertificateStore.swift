
import Foundation
import SideSign
import UIKit

enum CertificateStore {
    private enum KeychainKey {
        static let p12 = "signingCertificate.p12"
        static let teamIdentifier = "signingCertificate.teamID"
        static let serial = "signingCertificate.serial"
    }

    enum CertificateStoreError: LocalizedError {
        case cannotParseCachedCertificate

        var errorDescription: String? {
            switch self {
            case .cannotParseCachedCertificate:
                return "Cannot read the stored signing certificate."
            }
        }
    }

    @MainActor
    static func resolveCertificate(team: Team, session: Session) async throws -> KeyStore {
        let keychain = KeychainStore()
        let portalCertificates = try await DeveloperPortal.shared.fetchCertificates(for: team, session: session)

        if let cached = try loadCachedKeyStore(from: keychain),
           cached.teamIdentifier == team.identifier,
           let portalCert = portalCertificates.first(where: {
               $0.serialNumber.caseInsensitiveCompare(cached.keyStore.certificate.serialNumber) == .orderedSame
           })
        {
            var keyStore = cached.keyStore
            keyStore.certificate = portalCert
            return keyStore
        }

        if portalCertificates.isEmpty {
            return try await requestCertificate(team: team, session: session)
        }

        let iosDevelopmentCertificates = portalCertificates.filter { certificate in
            let nameLower = certificate.name.lowercased()
            return nameLower.contains("ios development") || nameLower.contains("iphone developer")
        }

        guard !iosDevelopmentCertificates.isEmpty else {
            return try await requestCertificate(team: team, session: session)
        }

        let toRevoke: [X509Certificate]
        if team.type == .free {
            toRevoke = iosDevelopmentCertificates
        } else {
            toRevoke = [iosDevelopmentCertificates.min(by: { $0.creationDate < $1.creationDate })!]
        }

        for certificate in toRevoke {
            _ = try await DeveloperPortal.shared.revokeCertificate(certificate, for: team, session: session)
        }

        return try await requestCertificate(team: team, session: session)
    }

    private static func requestCertificate(team: Team, session: Session) async throws -> KeyStore {
        let deviceName = await UIDevice.current.name
        let accountName = team.account?.firstName ?? team.name
        let machineName = "eLoader - \(accountName)'s \(deviceName)"

        let keyStore = try await DeveloperPortal.shared.addCertificate(
            machineName: machineName,
            type: .development,
            to: team,
            session: session
        )

        try save(keyStore, teamIdentifier: team.identifier, to: KeychainStore())
        return keyStore
    }

    private struct CachedCertificate {
        let keyStore: KeyStore
        let teamIdentifier: String
    }

    private static func loadCachedKeyStore(from keychain: KeychainStore) throws -> CachedCertificate? {
        guard let p12Data = try keychain.data(forKey: KeychainKey.p12),
              let teamIdentifier = try keychain.string(forKey: KeychainKey.teamIdentifier)
        else {
            return nil
        }
        do {
            return CachedCertificate(keyStore: try KeyStore(p12Data: p12Data), teamIdentifier: teamIdentifier)
        } catch {
            throw CertificateStoreError.cannotParseCachedCertificate
        }
    }

    private static func save(_ keyStore: KeyStore, teamIdentifier: String, to keychain: KeychainStore) throws {
        try keychain.setData(keyStore.exportP12(), forKey: KeychainKey.p12)
        try keychain.setString(teamIdentifier, forKey: KeychainKey.teamIdentifier)
        try keychain.setString(keyStore.certificate.serialNumber, forKey: KeychainKey.serial)
    }
}
