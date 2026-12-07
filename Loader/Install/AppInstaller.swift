
import Foundation
import Combine

@MainActor
final class AppInstaller: ObservableObject {
    enum InstallError: LocalizedError {
        case deviceNotReady
        case copyFailed

        var errorDescription: String? {
            switch self {
            case .deviceNotReady:
                return "LocalDevVPN is not connected or minimuxer is not ready"
            case .copyFailed:
                return "Failed to copy the IPA file."
            }
        }
    }

    /// Pipeline stages, in order. The progress bar shows stepIndex / count;
    /// AppSigner's progress messages map onto these labels.
    static let stepLabels = [
        "Refreshing Apple session…",
        "Unpacking IPA…",
        "Registering device…",
        "Certificate…",
        "Profiles…",
        "Signing…",
        "Sending…",
        "Installing…",
    ]

    @Published var isWorking = false
    @Published private(set) var stepIndex = 0
    @Published var status: String?
    @Published var error: String?
    @Published var lastInstalledName: String?

    func install(ipaURL: URL, auth: AppleAuth) async {
        guard !isWorking else { return }
        isWorking = true
        stepIndex = 0
        status = nil
        error = nil
        lastInstalledName = nil

        let hasScopedAccess = ipaURL.startAccessingSecurityScopedResource()
        let workingCopyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Loader-Inbox-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.copyItem(at: ipaURL, to: workingCopyURL)
        } catch {
            if hasScopedAccess { ipaURL.stopAccessingSecurityScopedResource() }
            self.error = InstallError.copyFailed.localizedDescription
            isWorking = false
            return
        }
        if hasScopedAccess { ipaURL.stopAccessingSecurityScopedResource() }

        var workDirectory: URL?
        defer {
            if let workDirectory = workDirectory {
                try? FileManager.default.removeItem(at: workDirectory)
            }
            try? FileManager.default.removeItem(at: workingCopyURL)
            isWorking = false
        }

        do {
            await DeviceConnection.shared.refreshStatus()
            guard DeviceConnection.shared.isReady else {
                throw InstallError.deviceNotReady
            }

            status = Self.stepLabels[0]
            try await auth.restoreSession()

            let signedApp = try await AppSigner().sign(
                ipaURL: workingCopyURL,
                auth: auth,
                progress: { [weak self] message in
                    guard let self else { return }
                    self.status = message
                    if let idx = Self.stepLabels.firstIndex(of: message) {
                        self.stepIndex = idx
                    }
                }
            )
            workDirectory = signedApp.workDirectory

            stepIndex = 6
            status = Self.stepLabels[6]
            try await DeviceConnection.shared.minimuxer.core.sendAppBundleAfc(
                bundleId: signedApp.bundleIdentifier,
                appURL: signedApp.appBundleURL
            )
            stepIndex = 7
            status = Self.stepLabels[7]
            try await DeviceConnection.shared.minimuxer.core.installAppBundle(
                bundleId: signedApp.bundleIdentifier,
                appName: signedApp.appName
            )

            stepIndex = Self.stepLabels.count
            lastInstalledName = signedApp.appName
            status = "Installed \(signedApp.appName)"
        } catch {
            self.error = error.localizedDescription
        }
    }
}
