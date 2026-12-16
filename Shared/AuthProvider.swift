import Foundation

/// Where GitHub credentials come from. The Mac app reads them from the `gh`
/// CLI; the iPad app will keep its own token in the Keychain. `AppModel` and
/// `SyncEngine` only talk to this protocol, so the shared code never names
/// `gh`.
protocol AuthProvider: Sendable {
    /// Signed-in accounts, active account first. Empty means signed out.
    func listAccounts() async throws -> [GHAccount]

    /// The API token for one account.
    func token(for account: GHAccount) async throws -> String

    /// Called when GitHub rejects an account's token with HTTP 401.
    func invalidate(account: GHAccount) async

    /// Forget every stored credential. A no-op where the app doesn't own the
    /// credentials (the Mac reads them from `gh`).
    func signOut() async

    /// Whether a 401 should send the app back to the signed-out screen. The
    /// Mac leaves `gh` alone and keeps showing the error instead.
    var signsOutOnUnauthorized: Bool { get }

    /// Provider-specific wording for the signed-out screen and access errors.
    var wording: AuthWording { get }
}

/// User-facing strings that depend on how the user signed in.
struct AuthWording: Sendable, Equatable {
    /// Shown as the error when no account is signed in.
    let noAccountMessage: String
    let signedOutTitle: String
    let signedOutDetail: String
    /// What the credential is called, e.g. "GitHub CLI token".
    let credentialName: String
    /// Extra hint for re-authorizing SSO, appended to the partial-results copy.
    /// Empty when there is nothing provider-specific to add.
    let ssoReauthorizeHint: String
}

/// Which screen the app shows for the current sign-in state.
enum AuthState: Sendable, Equatable {
    /// Accounts are being loaded.
    case loading
    /// No usable account: show the sign-in (or "run gh auth login") screen.
    case signedOut
    /// At least one account loaded.
    case signedIn
}
