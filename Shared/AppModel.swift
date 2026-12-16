import Foundation
import Observation
import CoreGraphics

@MainActor
@Observable
final class AppModel {
    var namespaces: [Namespace] = []
    var activeNamespace: Namespace?

    var snapshot: InboxSnapshot?

    /// The displayed "Awaiting your review" section. Distinct from
    /// `snapshot.reviewRequestedPRs` (the raw fetch) because it also carries
    /// recently-reviewed PRs that linger for a couple of sync cycles after they
    /// leave GitHub's requested set (issue #69). Maintained across syncs by the
    /// `ReviewSectionReconciler`.
    private(set) var reviewSection: [ReviewInboxPR] = []

    var lastError: String?

    /// A non-fatal access restriction on the current namespace's results, such
    /// as an SSO-unauthorized org whose PRs were silently dropped from search.
    /// Distinct from `lastError`: the fetch succeeded, but the inbox is
    /// incomplete (often empty). Drives the SSO message instead of a blank list.
    var accessRestriction: AccessRestriction?

    var isLoading: Bool = false
    var lastSyncedAt: Date?
    var hasCompletedFirstSync: Bool = false

    /// Drives which screen the inbox shows (loading, signed out, inbox).
    private(set) var authState: AuthState = .loading

    /// Global UI font-scale multiplier. Persisted in `UserDefaults` so the
    /// user's preferred zoom level survives relaunch. Applied at the root
    /// view via `.environment(\.uiFontScale, …)`.
    var uiFontScale: CGFloat {
        didSet {
            let clamped = UIFontScale.clamp(uiFontScale)
            if clamped != uiFontScale {
                uiFontScale = clamped
                return
            }
            defaults.set(Double(clamped), forKey: UIFontScale.defaultsKey)
        }
    }

    /// Where credentials come from (`gh` on Mac, the Keychain on iPad).
    @ObservationIgnored let auth: any AuthProvider

    /// Builds the API client for a host and token. Injectable so tests can
    /// route requests through a stubbed `URLSession`.
    @ObservationIgnored let makeClient: @Sendable (_ host: String, _ token: String) -> GitHubClient

    /// Bumped whenever results already in flight stop being wanted: sign-out
    /// and namespace switches. A fetch remembers the value it started with and
    /// drops its result (or its 401) if the value has moved on, so a late
    /// response can't write the previous account's or namespace's data back.
    @ObservationIgnored private(set) var generation = 0

    @ObservationIgnored private var sync: SyncEngine!
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var tokensByAccount: [String: String] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    private static let selectedNamespaceKey = "AgendumNeo.selectedNamespaceID"

    init(
        auth: any AuthProvider,
        makeClient: @escaping @Sendable (_ host: String, _ token: String) -> GitHubClient = {
            GitHubClient(host: $0, token: $1)
        },
        defaults: UserDefaults = .standard
    ) {
        self.auth = auth
        self.makeClient = makeClient
        self.defaults = defaults
        let storedScale = defaults.object(forKey: UIFontScale.defaultsKey) as? Double
        self.uiFontScale = UIFontScale.clamp(CGFloat(storedScale ?? Double(UIFontScale.actualSize)))
        self.sync = SyncEngine(model: self)
    }

    func zoomIn() {
        uiFontScale = UIFontScale.zoomIn(uiFontScale)
    }

    func zoomOut() {
        uiFontScale = UIFontScale.zoomOut(uiFontScale)
    }

    func resetZoom() {
        uiFontScale = UIFontScale.actualSize
    }

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        if DemoData.isEnabled {
            await loadDemoState()
            return
        }
        await loadNamespaces()
        if let active = activeNamespace {
            sync.start(namespace: active)
        }
    }

    private func loadDemoState() async {
        // Simulate a brief network round-trip so the loading screen is
        // actually visible in demo mode.
        try? await Task.sleep(for: .milliseconds(800))
        namespaces = DemoData.namespaces
        let chosen = namespaces.first(where: { $0.kind == .user }) ?? namespaces.first
        activeNamespace = chosen
        if let chosen {
            snapshot = DemoData.snapshot(for: chosen)
            reviewSection = DemoData.reviewSection(for: chosen)
            lastSyncedAt = Date()
        }
        lastError = nil
        hasCompletedFirstSync = true
        authState = .signedIn
    }

    /// Apply a freshly-fetched snapshot, reconciling the review section so
    /// recently-reviewed PRs linger for a couple of sync cycles before dropping
    /// off the "Awaiting your review" list (issue #69).
    func ingest(_ newSnapshot: InboxSnapshot, restriction: AccessRestriction? = nil) {
        reviewSection = ReviewSectionReconciler.reconcile(
            previous: reviewSection,
            fetched: newSnapshot.reviewRequestedPRs
        )
        snapshot = newSnapshot
        accessRestriction = restriction
    }

    func loadNamespaces() async {
        let started = generation
        do {
            let accounts = try await auth.listAccounts()
            guard started == generation else { return }
            guard !accounts.isEmpty else {
                self.namespaces = []
                self.activeNamespace = nil
                self.lastError = auth.wording.noAccountMessage
                self.hasCompletedFirstSync = true
                self.authState = .signedOut
                return
            }

            var all: [Namespace] = []
            for account in accounts {
                let token = try await auth.token(for: account)
                guard started == generation else { return }
                tokensByAccount[account.id] = token
                let client = makeClient(account.host, token)
                let ns = try await client.fetchNamespaces(forAccount: account)
                guard started == generation else { return }
                all.append(contentsOf: ns)
            }
            self.namespaces = all

            let chosen: Namespace?
            if let persisted = defaults.string(forKey: Self.selectedNamespaceKey),
               let match = all.first(where: { $0.id == persisted }) {
                chosen = match
            } else if let userNS = all.first(where: { $0.kind == .user }) {
                chosen = userNS
            } else {
                chosen = all.first
            }
            self.activeNamespace = chosen
            self.lastError = nil
            self.authState = all.isEmpty ? .signedOut : .signedIn
        } catch {
            guard started == generation, !Self.isCancellation(error) else { return }
            self.lastError = String(describing: error)
            self.hasCompletedFirstSync = true
            self.authState = namespaces.isEmpty ? .signedOut : .signedIn
        }
    }

    func selectNamespace(_ namespace: Namespace) {
        guard namespace != activeNamespace else { return }
        activeNamespace = namespace
        if DemoData.isEnabled {
            snapshot = DemoData.snapshot(for: namespace)
            reviewSection = DemoData.reviewSection(for: namespace)
            lastSyncedAt = Date()
            lastError = nil
            return
        }
        defaults.set(namespace.id, forKey: Self.selectedNamespaceKey)
        generation += 1
        snapshot = nil
        // Lingering reviewed rows belong to the namespace that produced them;
        // start the new namespace with a clean review section (issue #69).
        reviewSection = []
        lastSyncedAt = nil
        lastError = nil
        accessRestriction = nil
        sync.start(namespace: namespace)
    }

    func refresh() async {
        if DemoData.isEnabled {
            isLoading = true
            defer { isLoading = false }
            try? await Task.sleep(for: .seconds(4))
            if let ns = activeNamespace {
                snapshot = DemoData.snapshot(for: ns)
                reviewSection = DemoData.reviewSection(for: ns)
                lastSyncedAt = Date()
            }
            return
        }
        guard let ns = activeNamespace else {
            await loadNamespaces()
            if let activeNamespace {
                sync.start(namespace: activeNamespace)
            }
            return
        }
        await sync.fetchOnce(namespace: ns)
    }

    /// The cached token for an account, or a fresh one from the provider.
    func token(for account: GHAccount) async throws -> String {
        if let cached = tokensByAccount[account.id] {
            return cached
        }
        return try await auth.token(for: account)
    }

    /// Finish a sign-in: load accounts from scratch and start syncing. Called
    /// directly rather than through `.task`, which only runs once per view.
    func reloadAccounts() async {
        generation += 1
        sync.stop()
        tokensByAccount = [:]
        lastError = nil
        hasCompletedFirstSync = false
        authState = .loading
        let started = generation
        await loadNamespaces()
        if started == generation, let activeNamespace {
            sync.start(namespace: activeNamespace)
        }
    }

    /// Stop syncing and forget the account: everything a later sign-in must
    /// not see. Late results from before the sign-out are dropped via
    /// `generation`.
    func signOut() async {
        generation += 1
        sync.stop()
        tokensByAccount = [:]
        namespaces = []
        activeNamespace = nil
        snapshot = nil
        reviewSection = []
        accessRestriction = nil
        lastError = nil
        lastSyncedAt = nil
        isLoading = false
        hasCompletedFirstSync = false
        defaults.removeObject(forKey: Self.selectedNamespaceKey)
        authState = .signedOut
        await auth.signOut()
    }

    /// GitHub rejected `account`'s token. Ignored if it came from a fetch that
    /// started before a sign-out or namespace switch, so a stale 401 can't
    /// remove a fresh token. Returns true when the app signed out.
    func handleUnauthorized(account: GHAccount, startedAt started: Int) async -> Bool {
        guard started == generation else { return false }
        tokensByAccount[account.id] = nil
        await auth.invalidate(account: account)
        guard started == generation, auth.signsOutOnUnauthorized else { return false }
        await signOut()
        return true
    }

    /// Cancellation from Swift concurrency or from a cancelled `URLSession`
    /// request; neither is an error to show.
    nonisolated static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
