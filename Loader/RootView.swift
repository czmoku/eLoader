import SwiftUI

struct RootView: View {
    @EnvironmentObject var auth: AppleAuth
    @StateObject private var twoFactorPrompt = TwoFactorCodePrompt()
    @State private var restoreError: String?
    @State private var didAttemptRestore = false

    var body: some View {
        NavigationView {
            Group {
                if auth.isSignedIn {
                    InstallView()
                } else if restoreError != nil {
                    restoreErrorView
                } else if auth.hasStoredCredentials {
                    ProgressView("Signing in…")
                } else {
                    LoginView()
                }
            }
            .navigationTitle("eLoader")
        }
        .navigationViewStyle(.stack)
        .onAppear {
            let prompt = twoFactorPrompt
            auth.twoFactorCodeProvider = { await prompt.requestCode() }
        }
        .task {
            guard !didAttemptRestore else { return }
            didAttemptRestore = true
            await runRestore()
        }
        .sheet(isPresented: $twoFactorPrompt.isPresented) {
            TwoFactorSheet(prompt: twoFactorPrompt)
                .interactiveDismissDisabled()
        }
    }

    private var restoreErrorView: some View {
        VStack(spacing: 16) {
            Text(restoreError ?? "")
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            HStack {
                Button("Retry") {
                    restoreError = nil
                    Task { await runRestore() }
                }
                .buttonStyle(.borderedProminent)
                Button("Sign out") {
                    restoreError = nil
                    auth.signOut()
                }
            }
        }
    }

    private func runRestore() async {
        do {
            _ = try await auth.restoreSession()
        } catch {
            restoreError = error.localizedDescription
        }
    }
}

@MainActor
final class TwoFactorCodePrompt: ObservableObject {
    @Published var isPresented = false
    @Published var code = ""

    private var pendingContinuation: CheckedContinuation<String?, Never>?

    func requestCode() async -> String? {
        finish(code: nil)
        return await withCheckedContinuation { continuation in
            pendingContinuation = continuation
            code = ""
            isPresented = true
        }
    }

    func finish(code: String?) {
        guard let continuation = pendingContinuation else { return }
        pendingContinuation = nil
        isPresented = false
        let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.resume(returning: trimmed?.isEmpty == false ? trimmed : nil)
    }
}

private struct TwoFactorSheet: View {
    @ObservedObject var prompt: TwoFactorCodePrompt

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Apple sent a verification code to your trusted devices.")) {
                    TextField("6-digit code", text: $prompt.code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                }
            }
            .navigationTitle("Verification code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { prompt.finish(code: nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { prompt.finish(code: prompt.code) }
                        .disabled(prompt.code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
