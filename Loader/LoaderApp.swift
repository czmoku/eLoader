import SwiftUI

@main
struct LoaderApp: App {
    @StateObject private var auth = AppleAuth()
    @StateObject private var installer = AppInstaller()
    @ObservedObject private var device = DeviceConnection.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var pendingIpaURL: URL?

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .environmentObject(installer)
                .environmentObject(device)
                .onOpenURL { url in
                    handleOpen(url: url)
                }
                .onChange(of: auth.isSignedIn) { isSignedIn in
                    if isSignedIn {
                        startPendingInstall()
                    }
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        Task { await device.refreshStatus() }
                    }
                }
        }
    }

    private func handleOpen(url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else {
            Task { await device.refreshStatus() }
            return
        }
        pendingIpaURL = url
        if auth.isSignedIn {
            startPendingInstall()
        }
    }

    private func startPendingInstall() {
        guard let url = pendingIpaURL else { return }
        pendingIpaURL = nil
        let installer = self.installer
        let auth = self.auth
        Task {
            await installer.install(ipaURL: url, auth: auth)
            if url.pathComponents.contains("Inbox") {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
