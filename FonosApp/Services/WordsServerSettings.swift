import Foundation

/// Where to fetch the words list and how to sign in. URL, username and
/// password are all in the Keychain (the password is a secret, and the other
/// two identify the user's server); only the last-sync info is in UserDefaults.
struct WordsServerSettings: Sendable {
    static let defaultURL = "https://my-projects.chiq.me/projects"
    /// The default until the server renamed its route. Saving the settings
    /// stored it in the Keychain, so it is still there on existing installs.
    private static let retiredDefaultURL = "https://my-projects.chiq.me/words"

    struct Credentials: Equatable, Sendable {
        let url: String
        let username: String
        let password: String
    }

    private let defaults: UserDefaultsBox
    private let keychain: KeychainStore

    init(defaults: UserDefaults = .standard,
         keychain: KeychainStore = KeychainStore(service: "com.fonos.words-server")) {
        self.defaults = UserDefaultsBox(defaults)
        self.keychain = keychain
    }

    var url: String {
        guard let saved = read("url"), !saved.isEmpty, saved != Self.retiredDefaultURL else {
            return Self.defaultURL
        }
        return saved
    }
    var username: String { read("username") ?? "" }
    var password: String { read("password") ?? "" }

    /// nil until both a username and a password are saved: nothing is
    /// fetched without them.
    var credentials: Credentials? {
        guard !username.isEmpty, !password.isEmpty else { return nil }
        return Credentials(url: url, username: username, password: password)
    }

    func save(url: String, username: String, password: String) throws {
        try keychain.set(url.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "url")
        try keychain.set(username.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "username")
        try keychain.set(password, forKey: "password")
    }

    // MARK: Last sync

    struct LastSync: Equatable, Sendable {
        let count: Int
        let date: Date
    }

    var lastSync: LastSync? {
        guard let date = defaults.value.object(forKey: "words_last_sync_date") as? Date else { return nil }
        return LastSync(count: defaults.value.integer(forKey: "words_last_sync_count"), date: date)
    }

    func recordSync(count: Int, at date: Date = Date()) {
        defaults.value.set(date, forKey: "words_last_sync_date")
        defaults.value.set(count, forKey: "words_last_sync_count")
    }

    private func read(_ key: String) -> String? { try? keychain.get(key) }
}

/// UserDefaults is thread-safe but not declared Sendable on every SDK.
private struct UserDefaultsBox: @unchecked Sendable {
    let value: UserDefaults
    init(_ value: UserDefaults) { self.value = value }
}
