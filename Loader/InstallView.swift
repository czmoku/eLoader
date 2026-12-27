import SwiftUI
import UniformTypeIdentifiers

struct InstallView: View {
    @EnvironmentObject var auth: AppleAuth
    @EnvironmentObject var device: DeviceConnection
    @EnvironmentObject var installer: AppInstaller

    private enum FileImport {
        case pairing
        case ipa
    }

    @State private var importKind: FileImport = .pairing
    @State private var showImporter = false
    @State private var didStartOnce = false
    @State private var wireGuardConfigURL: URL?

    private var allowedTypes: [UTType] {
        switch importKind {
        case .ipa:
            return [UTType(filenameExtension: "ipa") ?? .data]
        case .pairing:
            return [
                UTType(filenameExtension: "mobiledevicepairing") ?? .data,
                .propertyList,
                .xml,
                .data,
            ]
        }
    }

    var body: some View {
        List {
            Section(header: Text("Account")) {
                if let account = auth.account {
                    Text("Signed in as \(account.appleID)")
                    if !account.name.isEmpty {
                        Text(account.name)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                if let team = auth.team {
                    Text("Team: \(team.name)")
                }
            }

            Section(header: Text("Device")) {
                if device.hasPairingFile {
                    HStack {
                        Text("Pairing file: OK")
                        Spacer()
                        Button("Change") { present(.pairing) }
                            .font(.footnote)
                    }
                } else {
                    Button("Import pairing file") { present(.pairing) }
                }

                Picker("VPN", selection: $device.vpnKind) {
                    ForEach(VPNKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("\(device.vpnKind.title): \(device.isVPNConnected ? "connected" : "not connected")")
                    Circle()
                        .fill(device.isVPNConnected ? Color.green : Color.red)
                        .frame(width: 10, height: 10)
                }
                switch device.vpnKind {
                case .localDevVPN:
                    if !device.isVPNConnected {
                        Button("Enable LocalDevVPN") {
                            device.openLocalDevVPN()
                        }
                    }
                case .wireGuard:
                    if !device.isVPNConnected {
                        Button("Add tunnel to WireGuard") {
                            do {
                                wireGuardConfigURL = try device.wireGuardConfigFile()
                            } catch {
                                device.lastError = error.localizedDescription
                            }
                        }
                        Link("Get WireGuard", destination: DeviceConnection.wireGuardAppStoreURL)
                        Text("Share the file to WireGuard, then turn on the eLoader tunnel there and come back.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Text(device.isReady ? "Ready to install" : "Not ready")
                    .foregroundColor(device.isReady ? .green : .gray)

                if let lastError = device.lastError {
                    Text(lastError)
                        .font(.footnote)
                        .foregroundColor(.red)
                }

                Button("Refresh") {
                    Task { await device.refreshStatus() }
                }
            }

            Section(header: Text("IPA installation")) {
                Button("Choose IPA file") { present(.ipa) }
                    .disabled(installer.isWorking || !device.isReady)

                if installer.isWorking {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(
                            value: Double(installer.stepIndex),
                            total: Double(AppInstaller.stepLabels.count)
                        )
                        .tint(.green)
                        Text(installer.status ?? "Working…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .animation(.easeInOut, value: installer.stepIndex)
                    .padding(.vertical, 4)
                }
                if let error = installer.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
                if let installedName = installer.lastInstalledName {
                    Text("Installed \(installedName)")
                        .font(.footnote)
                        .foregroundColor(.green)
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: allowedTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                switch importKind {
                case .pairing:
                    do {
                        try device.importPairingFile(from: url)
                        Task {
                            await device.start()
                            await device.refreshStatus()
                        }
                    } catch {
                        device.lastError = error.localizedDescription
                    }
                case .ipa:
                    Task { await installer.install(ipaURL: url, auth: auth) }
                }
            case .failure(let error):
                switch importKind {
                case .pairing:
                    device.lastError = error.localizedDescription
                case .ipa:
                    installer.error = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { wireGuardConfigURL != nil },
            set: { if !$0 { wireGuardConfigURL = nil } }
        )) {
            if let wireGuardConfigURL {
                ShareSheet(items: [wireGuardConfigURL])
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Sign out") {
                    auth.signOut()
                }
            }
        }
        .task {
            guard !didStartOnce else { return }
            didStartOnce = true
            if device.hasPairingFile {
                await device.start()
            }
            await device.refreshStatus()
        }
    }

    private func present(_ kind: FileImport) {
        importKind = kind
        showImporter = true
    }
}

/// UIActivityViewController for iOS 15 (ShareLink needs iOS 16).
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
