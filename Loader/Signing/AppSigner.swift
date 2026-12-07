
import Foundation
import SideSign
import UIKit
import Minimuxer

struct SignedApp {
    let appBundleURL: URL
    let bundleIdentifier: String
    let appName: String
    let workDirectory: URL
}

@MainActor
final class AppSigner {
    enum AppSignerError: LocalizedError {
        case notSignedIn
        case unknownTeamType
        case invalidAppBundle
        case emptyUDID
        case invalidAppGroupPlaceholder(String)
        case extensionBundleIDMismatch(original: String, extensionBundleID: String)
        case missingProvisioningProfile(bundleIdentifier: String)

        var errorDescription: String? {
            switch self {
            case .notSignedIn:
                return "No signed-in Apple account — sign in again."
            case .unknownTeamType:
                return "Unknown developer team type."
            case .invalidAppGroupPlaceholder(let group):
                return "App group '\(group)' contains the placeholder '$(APP_GROUP_IDENTIFIER)'."
            case .invalidAppBundle:
                return "No valid app bundle found in the IPA."
            case .emptyUDID:
                return "Minimuxer did not return the device UDID."
            case .extensionBundleIDMismatch(let original, let extensionBundleID):
                return "Extension identifier '\(extensionBundleID)' does not start with the app identifier '\(original)'."
            case .missingProvisioningProfile(let bundleIdentifier):
                return "No provisioning profile found for '\(bundleIdentifier)'."
            }
        }
    }

    private enum KeychainKey {
        static let deviceUDID = "deviceUDID"
    }

    private let keychain = KeychainStore()

    func sign(ipaURL: URL, auth: AppleAuth, progress: @escaping (String) -> Void) async throws -> SignedApp {
        guard let team = auth.team, let session = auth.session else {
            throw AppSignerError.notSignedIn
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Loader-Resign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        do {
            progress("Unpacking IPA…")
            let stagedAppURL = try FileManager.default.unzipAppBundle(at: ipaURL, to: workDir)
            guard let appBundle = AppBundle(fileURL: stagedAppURL) else {
                throw AppSignerError.invalidAppBundle
            }
            let originalBundleID = appBundle.bundleIdentifier
            let appName = appBundle.name

            progress("Registering device…")
            let udid = try await fetchDeviceUDID()
            try await registerDevice(udid: udid, team: team, session: session)

            progress("Certificate…")
            let keyStore = try await CertificateStore.resolveCertificate(team: team, session: session)

            progress("Profiles…")
            let targetBundleID = originalBundleID + "." + team.identifier
            let portal = PortalSessionCache(team: team, session: session)
            var profiles: [String: ProvisioningProfile] = [:]

            let mainAppID = try await portal.registerAppID(name: appName, bundleIdentifier: targetBundleID)
            let mainAppIDWithFeatures = try await portal.updateFeatures(appID: mainAppID, entitlements: appBundle.entitlements)
            let mainAppIDWithGroups = try await portal.updateAppGroups(appID: mainAppIDWithFeatures, entitlements: appBundle.entitlements)
            profiles[targetBundleID] = try await portal.downloadProfile(for: mainAppIDWithGroups)

            var extensionProfiles: [(originalBundleID: String, finalBundleID: String, profile: ProvisioningProfile)] = []
            for appExtension in appBundle.appExtensions.sorted(by: { $0.bundleIdentifier < $1.bundleIdentifier }) {
                guard appExtension.bundleIdentifier.hasPrefix(originalBundleID + ".") else {
                    throw AppSignerError.extensionBundleIDMismatch(original: originalBundleID, extensionBundleID: appExtension.bundleIdentifier)
                }
                let suffix = String(appExtension.bundleIdentifier.dropFirst(originalBundleID.count))
                let finalBundleID = targetBundleID + suffix
                let appID = try await portal.registerAppID(name: appName + " " + appExtension.name, bundleIdentifier: finalBundleID)
                let appIDWithFeatures = try await portal.updateFeatures(appID: appID, entitlements: appExtension.entitlements)
                let appIDWithGroups = try await portal.updateAppGroups(appID: appIDWithFeatures, entitlements: appExtension.entitlements)
                let profile = try await portal.downloadProfile(for: appIDWithGroups)
                profiles[finalBundleID] = profile
                extensionProfiles.append((appExtension.bundleIdentifier, finalBundleID, profile))
            }

            progress("Signing…")
            guard let mainProfile = profiles[targetBundleID] else {
                throw AppSignerError.missingProvisioningProfile(bundleIdentifier: targetBundleID)
            }
            try prepare(appBundle, newBundleID: mainProfile.bundleIdentifier, profile: mainProfile)
            for (originalID, finalBundleID, profile) in extensionProfiles {
                guard let appExtension = appBundle.appExtensions.first(where: { $0.bundleIdentifier == originalID }) else {
                    throw AppSignerError.missingProvisioningProfile(bundleIdentifier: finalBundleID)
                }
                try prepare(appExtension, newBundleID: finalBundleID, profile: profile)
            }

            let signer = AppBundleSigner(team: team, keyStore: keyStore)
            try await signer.signApp(at: appBundle.fileURL, provisioningProfiles: Array(profiles.values))

            return SignedApp(
                appBundleURL: appBundle.fileURL,
                bundleIdentifier: mainProfile.bundleIdentifier,
                appName: appBundle.fileURL.lastPathComponent,
                workDirectory: workDir
            )
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
    }

    private func fetchDeviceUDID() async throws -> String {
        if let cached = try keychain.string(forKey: KeychainKey.deviceUDID), !cached.isEmpty {
            return cached
        }
        let udid = try await DeviceConnection.shared.minimuxer.core.fetchUDID()
        guard !udid.isEmpty else {
            throw AppSignerError.emptyUDID
        }
        try keychain.setString(udid, forKey: KeychainKey.deviceUDID)
        return udid
    }

    private func registerDevice(udid: String, team: Team, session: Session) async throws {
        let devices = try await DeveloperPortal.shared.fetchDevices(for: team, types: .all, session: session)
        if devices.contains(where: { $0.identifier.caseInsensitiveCompare(udid) == .orderedSame }) {
            return
        }
        let deviceType: DeviceType = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        _ = try await DeveloperPortal.shared.registerDevice(
            name: UIDevice.current.name,
            identifier: udid,
            type: deviceType,
            team: team,
            session: session
        )
    }

    private func prepare(_ appBundle: AppBundle, newBundleID: String, profile: ProvisioningProfile) throws {
        let identifier = appBundle.bundleIdentifier
        let parser = try InfoPlistParser(plistURL: appBundle.infoPlistURL)
        var infoDictionary = parser.rawDictionary as [String: Any]

        let updatedBundleID = newBundleID
        infoDictionary[kCFBundleIdentifierKey as String] = updatedBundleID

        if identifier != updatedBundleID, let taskIDs = infoDictionary["BGTaskSchedulerPermittedIdentifiers"] as? [String] {
            infoDictionary["BGTaskSchedulerPermittedIdentifiers"] = rewrittenTaskSchedulerIdentifiers(taskIDs, from: identifier, to: updatedBundleID)
        }

        infoDictionary.removeValue(forKey: "DTXcode")
        infoDictionary.removeValue(forKey: "DTXcodeBuild")

        if let appGroups = profile.entitlements[Entitlement.appGroups.rawValue] as? [String],
           var extensionInfo = infoDictionary["NSExtension"] as? [String: Any],
           let appGroup = extensionInfo["NSExtensionFileProviderDocumentGroup"] as? String,
           let localAppGroup = appGroups.filter({ $0.contains(appGroup) }).min(by: { $0.count < $1.count }) {
            extensionInfo["NSExtensionFileProviderDocumentGroup"] = localAppGroup
            infoDictionary["NSExtension"] = extensionInfo
        }

        try InfoPlistParser(dictionary: infoDictionary).write(to: appBundle.infoPlistURL)

        let codeSignatureURL = appBundle.fileURL.appendingPathComponent("_CodeSignature")
        if FileManager.default.fileExists(atPath: codeSignatureURL.path) {
            try FileManager.default.removeItem(at: codeSignatureURL)
        }
    }

    private func rewrittenTaskSchedulerIdentifiers(_ taskIDs: [String], from originalBundleID: String, to newBundleID: String) -> [String] {
        var seen = Set<String>()
        var rewrittenTaskIDs = [String]()
        for taskID in taskIDs {
            let rewritten: String
            if taskID == newBundleID || taskID.hasPrefix(newBundleID + ".") {
                rewritten = taskID
            } else if taskID == originalBundleID || taskID.hasPrefix(originalBundleID + ".") {
                rewritten = newBundleID + taskID.dropFirst(originalBundleID.count)
            } else {
                rewritten = taskID
            }
            if seen.insert(rewritten).inserted {
                rewrittenTaskIDs.append(rewritten)
            }
        }
        return rewrittenTaskIDs
    }
}

@MainActor
private final class PortalSessionCache {
    private let team: Team
    private let session: Session
    private var appIDs: [AppID]?
    private var appGroups: [AppGroup]?

    init(team: Team, session: Session) {
        self.team = team
        self.session = session
    }

    func registerAppID(name: String, bundleIdentifier: String) async throws -> AppID {
        if appIDs == nil {
            appIDs = try await DeveloperPortal.shared.fetchAppIDs(for: team, session: session)
        }
        if let appID = appIDs?.first(where: { $0.bundleIdentifier.lowercased() == bundleIdentifier.lowercased() }) {
            return appID
        }
        let appID = try await DeveloperPortal.shared.addAppID(
            withName: Self.sanitizeAppIDName(name: name, bundleIdentifier: bundleIdentifier),
            bundleIdentifier: bundleIdentifier,
            team: team,
            session: session
        )
        appIDs?.append(appID)
        return appID
    }

    func updateFeatures(appID: AppID, entitlements: [String: any Sendable]) async throws -> AppID {
        guard let allowedFeatures = team.type.allowedFeatures else {
            throw AppSigner.AppSignerError.unknownTeamType
        }

        var targetFeatures: [Feature: String] = [:]
        for (key, value) in entitlements {
            guard let feature = Feature(entitlement: Entitlement(key)) else { continue }
            let isEnabled = (value as? [Any])?.isEmpty == false || (value as? Bool) ?? true
            if allowedFeatures.contains(feature) {
                targetFeatures[feature] = isEnabled ? "true" : "false"
            }
        }

        if allowedFeatures.contains(.appGroups) {
            targetFeatures[.appGroups] = "true"
        }

        let needsUpdate = targetFeatures.contains { feature, targetValue in
            (appID.features[feature] ?? "false") != targetValue
        }
        guard needsUpdate else { return appID }

        var updated = appID
        updated.features = targetFeatures
        return try await DeveloperPortal.shared.updateAppID(updated, team: team, session: session)
    }

    func updateAppGroups(appID: AppID, entitlements: [String: any Sendable]) async throws -> AppID {
        guard var applicationGroups = entitlements[Entitlement.appGroups.rawValue] as? [String],
              !applicationGroups.isEmpty else {
            return appID
        }

        for group in applicationGroups where group.contains("$(APP_GROUP_IDENTIFIER)") {
            throw AppSigner.AppSignerError.invalidAppGroupPlaceholder(group)
        }

        if appGroups == nil {
            appGroups = try await DeveloperPortal.shared.fetchAppGroups(for: team, session: session)
        }

        var groups: [AppGroup] = []
        var seenGroupIDs = Set<String>()
        for groupIdentifier in applicationGroups {
            let adjustedGroupIdentifier = groupIdentifier + "." + team.identifier
            guard seenGroupIDs.insert(adjustedGroupIdentifier).inserted else { continue }

            if let existing = appGroups?.first(where: { $0.identifier == adjustedGroupIdentifier }) {
                groups.append(existing)
                continue
            }
            let name = "eLoader " + groupIdentifier.replacingOccurrences(of: ".", with: " ")
            let newGroup = try await DeveloperPortal.shared.addAppGroup(
                name: name,
                groupIdentifier: adjustedGroupIdentifier,
                team: team,
                session: session
            )
            appGroups?.append(newGroup)
            groups.append(newGroup)
        }

        return try await DeveloperPortal.shared.assignAppGroups(groups, to: appID, team: team, session: session)
    }

    func downloadProfile(for appID: AppID) async throws -> ProvisioningProfile {
        let deviceType: DeviceType = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        return try await DeveloperPortal.shared.downloadProvisioningProfile(for: appID, deviceType: deviceType, team: team, session: session)
    }

    private static func sanitizeAppIDName(name: String, bundleIdentifier: String) -> String {
        let sanitizedName = sanitizeToAscii(name)
        if !sanitizedName.isEmpty {
            return sanitizedName
        }
        return sanitizeToAscii(bundleIdentifier)
    }

    private static func sanitizeToAscii(_ string: String) -> String {
        let romanized = string.applyingTransform(.toLatin, reverse: false) ?? string

        let asciiConverted: String
        if let icuTransliterated = romanized.applyingTransform(StringTransform("Latin-ASCII"), reverse: false) {
            asciiConverted = icuTransliterated
        } else if let lossyData = romanized.data(using: .ascii, allowLossyConversion: true),
                  let lossyString = String(data: lossyData, encoding: .ascii) {
            asciiConverted = lossyString
        } else {
            asciiConverted = romanized
        }

        var result = ""
        result.reserveCapacity(min(asciiConverted.utf8.count, 50))
        var lastWasSpace = true

        for scalar in asciiConverted.unicodeScalars {
            if result.count >= 50 { break }

            if (scalar.value >= 0x30 && scalar.value <= 0x39) ||
               (scalar.value >= 0x41 && scalar.value <= 0x5A) ||
               (scalar.value >= 0x61 && scalar.value <= 0x7A) {
                result.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                result.append(" ")
                lastWasSpace = true
            }
        }

        if lastWasSpace, !result.isEmpty {
            result.removeLast()
        }

        return result
    }
}
