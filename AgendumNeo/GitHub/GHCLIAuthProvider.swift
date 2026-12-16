import Foundation

/// The Mac's `AuthProvider`: credentials come from the `gh` CLI, which the app
/// never modifies.
struct GHCLIAuthProvider: AuthProvider {
    func listAccounts() async throws -> [GHAccount] {
        try await GHCLI.listAccounts()
    }

    func token(for account: GHAccount) async throws -> String {
        try await GHCLI.token(for: account)
    }

    /// Nothing to do: `AppModel` drops its cached token, so the next fetch
    /// asks `gh` again and picks up a fresh `gh auth login` without a relaunch.
    func invalidate(account: GHAccount) async {}

    func signOut() async {}

    var signsOutOnUnauthorized: Bool { false }

    var wording: AuthWording { .ghCLI }
}

extension AuthWording {
    static let ghCLI = AuthWording(
        noAccountMessage: "No authenticated `gh` account found. Run `gh auth login`.",
        signedOutTitle: "GitHub Sign-In Required",
        signedOutDetail: "Run `gh auth login` and refresh Agendum Neo.",
        credentialName: "GitHub CLI token",
        ssoReauthorizeHint: " (or run `gh auth login` again and complete the SSO prompt)"
    )
}
