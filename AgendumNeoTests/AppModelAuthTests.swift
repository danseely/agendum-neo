import Testing
import Foundation
import Synchronization
@testable import AgendumNeo

// MARK: - Test doubles

/// An in-memory `AuthProvider` that records what the model asked of it.
final class FakeAuthProvider: AuthProvider {
    struct Calls {
        var invalidated: [GHAccount] = []
        var signOuts = 0
    }

    let accounts: [GHAccount]
    let signsOutOnUnauthorized: Bool
    private let calls = Mutex(Calls())

    init(accounts: [GHAccount] = [], signsOutOnUnauthorized: Bool = false) {
        self.accounts = accounts
        self.signsOutOnUnauthorized = signsOutOnUnauthorized
    }

    var recorded: Calls { calls.withLock { $0 } }

    func listAccounts() async throws -> [GHAccount] { accounts }
    func token(for account: GHAccount) async throws -> String { "token-\(account.login)" }
    func invalidate(account: GHAccount) async { calls.withLock { $0.invalidated.append(account) } }
    func signOut() async { calls.withLock { $0.signOuts += 1 } }

    var wording: AuthWording {
        AuthWording(
            noAccountMessage: "No account.",
            signedOutTitle: "Signed out",
            signedOutDetail: "Sign in.",
            credentialName: "test token",
            ssoReauthorizeHint: ""
        )
    }
}

/// Routes each test's requests to that test's own handler, keyed by a header
/// on the test's `URLSession`, so suites running in parallel don't collide.
private final class RoutedURLProtocol: URLProtocol {
    enum Reply: Sendable {
        case http(Int, String)
        case failure(URLError.Code)
    }

    typealias Handler = @Sendable (_ isInboxQuery: Bool) -> Reply

    private static let handlers = Mutex<[String: Handler]>([:])
    private static let routeHeader = "X-Test-Route"

    static func makeSession(handler: @escaping Handler) -> URLSession {
        let route = UUID().uuidString
        handlers.withLock { $0[route] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RoutedURLProtocol.self]
        config.httpAdditionalHeaders = [routeHeader: route]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard
            let route = request.value(forHTTPHeaderField: Self.routeHeader),
            let handler = Self.handlers.withLock({ $0[route] }),
            let url = request.url
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let body = String(data: Self.readBody(from: request) ?? Data(), encoding: .utf8) ?? ""
        // URLSession loads on its own thread, so a handler may block on a gate.
        switch handler(body.contains("query Inbox")) {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let text):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// Holds an inbox response until the test releases it, and reports when the
/// request has arrived.
private final class Gate: Sendable {
    private let state = Mutex((armed: false, arrived: false))
    private let semaphore = DispatchSemaphore(value: 0)

    func arm() { state.withLock { $0.armed = true } }
    var arrived: Bool { state.withLock { $0.arrived } }
    func release() { semaphore.signal() }

    /// Called from the protocol's background queue.
    func passThrough() {
        let armed = state.withLock { s -> Bool in
            guard s.armed else { return false }
            s.armed = false
            s.arrived = true
            return true
        }
        if armed { semaphore.wait() }
    }
}

private let octocat = GHAccount(host: "github.com", login: "octocat", isActive: true)

private let namespacesBody = """
{"data":{"viewer":{"login":"octocat","organizations":{"nodes":[{"login":"acme"}]}}}}
"""

private let emptyInboxBody = """
{"data":{"authored":{"nodes":[]},"reviewRequested":{"nodes":[]},"assignedIssues":{"nodes":[]}}}
"""

@MainActor
private func makeModel(
    auth: FakeAuthProvider,
    inbox: @escaping @Sendable () -> RoutedURLProtocol.Reply = { .http(200, emptyInboxBody) }
) -> (AppModel, UserDefaults) {
    let session = RoutedURLProtocol.makeSession { isInbox in
        isInbox ? inbox() : .http(200, namespacesBody)
    }
    let defaults = UserDefaults(suiteName: "AppModelAuthTests.\(UUID().uuidString)")!
    let model = AppModel(
        auth: auth,
        makeClient: { GitHubClient(host: $0, token: $1, session: session) },
        defaults: defaults
    )
    return (model, defaults)
}

/// Wait (up to two seconds) for a condition set by work running elsewhere.
@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}

// MARK: - Tests

@Suite("App model sign-in state")
@MainActor
struct AppModelAuthTests {

    @Test("No accounts shows the provider's signed-out copy")
    func noAccountsSignedOut() async {
        let (model, _) = makeModel(auth: FakeAuthProvider())
        #expect(model.authState == .loading)
        await model.reloadAccounts()
        #expect(model.authState == .signedOut)
        #expect(model.lastError == "No account.")
        #expect(model.hasCompletedFirstSync)
    }

    @Test("Loading accounts signs in and the first sync completes")
    func signInLoadsAndSyncs() async throws {
        let (model, _) = makeModel(auth: FakeAuthProvider(accounts: [octocat]))
        await model.reloadAccounts()
        #expect(model.authState == .signedIn)
        #expect(model.namespaces.map(\.owner) == ["octocat", "acme"])
        #expect(model.activeNamespace?.kind == .user)
        try await waitUntil { model.hasCompletedFirstSync }
        #expect(model.snapshot != nil)
        #expect(model.lastError == nil)
    }

    @Test("Sign-out clears every piece of account state")
    func signOutResets() async throws {
        let auth = FakeAuthProvider(accounts: [octocat])
        let (model, defaults) = makeModel(auth: auth)
        await model.reloadAccounts()
        try await waitUntil { model.hasCompletedFirstSync }
        let org = try #require(model.namespaces.first { $0.kind == .org })
        model.selectNamespace(org)
        try await waitUntil { model.snapshot != nil }

        await model.signOut()

        #expect(model.authState == .signedOut)
        #expect(model.namespaces.isEmpty)
        #expect(model.activeNamespace == nil)
        #expect(model.snapshot == nil)
        #expect(model.reviewSection.isEmpty)
        #expect(model.accessRestriction == nil)
        #expect(model.lastError == nil)
        #expect(model.lastSyncedAt == nil)
        #expect(model.isLoading == false)
        #expect(model.hasCompletedFirstSync == false)
        #expect(defaults.string(forKey: "AgendumNeo.selectedNamespaceID") == nil)
        #expect(auth.recorded.signOuts == 1)
    }

    @Test("A 401 signs out when the provider says so")
    func unauthorizedSignsOut() async throws {
        let auth = FakeAuthProvider(accounts: [octocat], signsOutOnUnauthorized: true)
        let (model, _) = makeModel(auth: auth, inbox: { .http(401, "Bad credentials") })
        await model.reloadAccounts()
        try await waitUntil { model.authState == .signedOut }
        #expect(auth.recorded.invalidated.map(\.id) == [octocat.id])
        #expect(auth.recorded.signOuts == 1)
        #expect(model.lastError == nil)
    }

    @Test("A 401 on the Mac provider shows the error and stays signed in")
    func unauthorizedShowsError() async throws {
        let auth = FakeAuthProvider(accounts: [octocat], signsOutOnUnauthorized: false)
        let (model, _) = makeModel(auth: auth, inbox: { .http(401, "Bad credentials") })
        await model.reloadAccounts()
        try await waitUntil { model.lastError != nil }
        #expect(model.lastError?.hasPrefix("GitHub HTTP 401") == true)
        #expect(model.authState == .signedIn)
        #expect(auth.recorded.invalidated.map(\.id) == [octocat.id])
        #expect(auth.recorded.signOuts == 0)
    }

    @Test("A cancelled request is not shown as an error")
    func cancelledRequestIsSilent() async {
        let (model, _) = makeModel(
            auth: FakeAuthProvider(accounts: [octocat]),
            inbox: { .failure(.cancelled) }
        )
        await model.reloadAccounts()
        await model.refresh()
        #expect(model.lastError == nil)
    }

    @Test("A result that arrives after sign-out is dropped")
    func lateResultDropped() async throws {
        let gate = Gate()
        let (model, _) = makeModel(
            auth: FakeAuthProvider(accounts: [octocat]),
            inbox: { gate.passThrough(); return .http(200, emptyInboxBody) }
        )
        await model.reloadAccounts()
        try await waitUntil { model.hasCompletedFirstSync }

        gate.arm()
        let refresh = Task { await model.refresh() }
        try await waitUntil { gate.arrived }
        await model.signOut()
        gate.release()
        await refresh.value

        #expect(model.snapshot == nil)
        #expect(model.lastSyncedAt == nil)
        #expect(model.hasCompletedFirstSync == false)
        #expect(model.authState == .signedOut)
    }

    @Test("A 401 that arrives after sign-out doesn't invalidate anything")
    func late401Ignored() async throws {
        let gate = Gate()
        let auth = FakeAuthProvider(accounts: [octocat], signsOutOnUnauthorized: true)
        let (model, _) = makeModel(auth: auth, inbox: {
            gate.passThrough()
            return gate.arrived ? .http(401, "Bad credentials") : .http(200, emptyInboxBody)
        })
        await model.reloadAccounts()
        try await waitUntil { model.hasCompletedFirstSync }

        gate.arm()
        let refresh = Task { await model.refresh() }
        try await waitUntil { gate.arrived }
        await model.signOut()
        gate.release()
        await refresh.value

        #expect(auth.recorded.invalidated.isEmpty)
        #expect(auth.recorded.signOuts == 1)
        #expect(model.lastError == nil)
    }
}
