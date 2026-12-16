import Foundation

@MainActor
final class SyncEngine {
    private weak var model: AppModel?
    private var task: Task<Void, Never>?
    private static let interval: Duration = .seconds(5 * 60)

    init(model: AppModel) {
        self.model = model
    }

    deinit {
        task?.cancel()
    }

    func start(namespace: Namespace) {
        stop()
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.fetchOnce(namespace: namespace)
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func fetchOnce(namespace: Namespace) async {
        guard let model else { return }
        let started = model.generation
        model.isLoading = true
        defer {
            // A newer fetch owns the spinner once the generation moves on.
            if model.generation == started {
                model.isLoading = false
            }
        }
        let account = GHAccount(
            host: namespace.host,
            login: namespace.accountLogin,
            isActive: false
        )
        do {
            let token = try await model.token(for: account)
            let client = model.makeClient(namespace.host, token)
            let result = try await client.fetchInbox(for: namespace)
            guard model.generation == started else { return }
            model.ingest(result.snapshot, restriction: result.restriction)
            model.lastSyncedAt = Date()
            model.lastError = nil
            model.hasCompletedFirstSync = true
        } catch {
            guard model.generation == started, !AppModel.isCancellation(error) else { return }
            if case GitHubError.httpStatus(401, _) = error,
               await model.handleUnauthorized(account: account, startedAt: started) {
                return
            }
            guard model.generation == started else { return }
            model.lastError = errorMessage(error)
            model.accessRestriction = nil
            model.hasCompletedFirstSync = true
        }
    }

    private func errorMessage(_ error: any Error) -> String {
        switch error {
        case let e as GitHubError:
            switch e {
            case .httpStatus(let code, let body):
                return "GitHub HTTP \(code): \(body.prefix(200))"
            case .graphQLErrors(let msgs):
                return "GitHub: \(msgs.joined(separator: "; "))"
            case .decoding(let m): return "Decode error: \(m)"
            }
        default:
            return String(describing: error)
        }
    }
}
