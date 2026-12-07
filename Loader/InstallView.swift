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

                HStack {
                    Text("LocalDevVPN: \(device.isVPNConnected ? "connected" : "not connected")")
                    Circle()
                        .fill(device.isVPNConnected ? Color.green : Color.red)
                        .frame(width: 10, height: 10)
                }
                if !device.isVPNConnected {
                    Button("Enable LocalDevVPN") {
                        device.openLocalDevVPN()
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
