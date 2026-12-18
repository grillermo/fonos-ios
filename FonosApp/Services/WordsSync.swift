import Foundation

/// Keeps the "My projects" vocab book in step with the words server.
///
/// The server always wins: a good answer overwrites the book's terms. Anything
/// else (offline, wrong credentials, an empty answer) leaves the cached book
/// alone; the book in VocabStore *is* the cache.
@MainActor
final class WordsSync: ObservableObject {

    enum Status: Equatable {
        case needsCredentials
        case idle
        case syncing
        case synced(count: Int, at: Date)
        case failed(WordsClient.Failure)
        case emptyList
    }

    enum TestResult: Equatable {
        case success(count: Int)
        case failure(WordsClient.Failure)
    }

    @Published private(set) var status: Status

    private let client: WordsClient
    private let settings: WordsServerSettings
    private let store: VocabStore
    private var inFlight: Task<Void, Never>?

    init(client: WordsClient = WordsClient(),
         settings: WordsServerSettings = WordsServerSettings(),
         store: VocabStore = VocabStore()) {
        self.client = client
        self.settings = settings
        self.store = store
        if settings.credentials == nil {
            status = .needsCredentials
        } else if let last = settings.lastSync {
            status = .synced(count: last.count, at: last.date)
        } else {
            status = .idle
        }
    }

    /// Fetch and apply. Safe to call from every trigger: calls made while a
    /// request is running wait for that one instead of starting another.
    ///
    /// `force` is for right after the credentials changed: a request already
    /// running read the old ones, so wait for it to finish and then run a new one.
    func refresh(force: Bool = false) async {
        if let running = inFlight {
            if !force { return await running.value }
            await running.value
            // Another forced caller may have started the next run while we waited;
            // it began after our credentials were saved, so join it.
            if let next = inFlight { return await next.value }
        }
        let task = Task { await self.run(); self.inFlight = nil }
        inFlight = task
        await task.value
    }

    /// Try credentials exactly as typed, without saving them or touching the list.
    func test(url: String, username: String, password: String) async -> TestResult {
        do {
            let words = try await client.fetch(url: url, username: username, password: password)
            return .success(count: words.count)
        } catch let failure as WordsClient.Failure {
            return .failure(failure)
        } catch {
            return .failure(.offline)
        }
    }

    private func run() async {
        guard let credentials = settings.credentials else {
            status = .needsCredentials
            return
        }
        status = .syncing
        do {
            let words = try await client.fetch(url: credentials.url,
                                               username: credentials.username,
                                               password: credentials.password)
            guard !words.isEmpty else {
                status = .emptyList
                return
            }
            store.applyServerWords(words)
            let now = Date()
            settings.recordSync(count: words.count, at: now)
            status = .synced(count: words.count, at: now)
        } catch let failure as WordsClient.Failure {
            status = .failed(failure)
        } catch {
            status = .failed(.offline)
        }
    }
}
