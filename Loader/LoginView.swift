import SwiftUI

struct LoginView: View {
    @EnvironmentObject var auth: AppleAuth
    @State private var appleID = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @State private var serverChoice = ""
    @State private var customServer = ""
    @State private var didLoadServer = false

    private static let customTag = "custom"

    private var canSignIn: Bool {
        !appleID.isEmpty && !password.isEmpty && !isSigningIn
            && (serverChoice != Self.customTag || URL(string: customServer)?.scheme?.hasPrefix("http") == true)
    }

    var body: some View {
        Form {
            Section {
                TextField("Apple ID", text: $appleID)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            }
            Section(header: Text("Anisette server"),
                    footer: Text("Mac-based servers only — Apple rejects Android-based anisette.")) {
                Picker("Server", selection: $serverChoice) {
                    Text("Automatic").tag("")
                    ForEach(AppleAuth.anisetteServers, id: \.absoluteString) { url in
                        Text(url.host ?? url.absoluteString).tag(url.absoluteString)
                    }
                    Text("Custom…").tag(Self.customTag)
                }
                if serverChoice == Self.customTag {
                    TextField("https://…", text: $customServer)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                }
            }
            Section {
                Button(action: signIn) {
                    HStack {
                        if isSigningIn {
                            ProgressView()
                        }
                        Text("Sign in")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(!canSignIn)
            }
            Section {
                Text("Your password is stored in the keychain on this device — you only sign in once.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle("Sign in")
        .onAppear(perform: loadServerChoice)
    }

    private func signIn() {
        guard canSignIn else { return }
        errorMessage = nil
        auth.anisetteServer = serverChoice == Self.customTag ? customServer : serverChoice
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await auth.signIn(appleID: appleID, password: password)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadServerChoice() {
        guard !didLoadServer else { return }
        didLoadServer = true
        let saved = auth.anisetteServer
        if saved.isEmpty || AppleAuth.anisetteServers.contains(where: { $0.absoluteString == saved }) {
            serverChoice = saved
        } else {
            serverChoice = Self.customTag
            customServer = saved
        }
    }
}
