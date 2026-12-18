import SwiftUI

/// Settings › Vocab › Words server: where the "My projects" word list comes
/// from. Nothing syncs until a username and password are saved.
struct WordsServerSection: View {
    @EnvironmentObject private var sync: WordsSync
    private let settings = WordsServerSettings()

    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var testMessage: String?
    @State private var saveError: String?
    @State private var loaded = false

    var body: some View {
        Section {
            TextField("URL", text: $url)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)

            Button {
                Task { await test() }
            } label: {
                HStack {
                    Label("Test", systemImage: "checkmark.seal")
                    if testing { Spacer(); ProgressView() }
                }
            }
            .disabled(testing || username.isEmpty || password.isEmpty)

            if let testMessage {
                Text(testMessage).font(.system(size: 13)).foregroundColor(.secondary)
            }

            Button {
                saveAndSync()
            } label: {
                Label("Save & Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(username.isEmpty || password.isEmpty)

            Text(statusLine)
                .font(.system(size: 13))
                .foregroundColor(statusIsProblem ? .orange : .secondary)
            if let saveError {
                Text(saveError).font(.system(size: 13)).foregroundColor(.red)
            }
        } header: {
            Text("Words Server")
        } footer: {
            Text(
                """
                Your own server's list of project names that speech recognition \
                tends to misspell. It replaces the "My projects" book every time \
                the app opens; offline, the last list keeps working.
                """
            )
        }
        .onAppear {
            // Attached to a Section, this runs once per row; load only once so
            // it never overwrites what the user is typing.
            guard !loaded else { return }
            loaded = true
            url = settings.url
            username = settings.username
            password = settings.password
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmed.isEmpty ? WordsServerSettings.defaultURL : trimmed
        switch await sync.test(url: target, username: username, password: password) {
        case .success(let count):
            testMessage = count == 0 ? "The server sent an empty list." : "Works: \(count) words"
        case .failure(let failure): testMessage = Self.describe(failure)
        }
    }

    private func saveAndSync() {
        do {
            try settings.save(url: url, username: username, password: password)
            saveError = nil
        } catch {
            saveError = "Couldn't save: \(error.localizedDescription)"
            return
        }
        Task { await sync.refresh(force: true) }
    }

    private var statusLine: String {
        let cached = settings.lastSync.map { "\($0.count) words cached" }
        switch sync.status {
        case .needsCredentials: return "Sign in to sync."
        case .idle: return "Not synced yet."
        case .syncing: return "Syncing…"
        case .synced(let count, let date):
            return "\(count) words · synced \(date.formatted(.relative(presentation: .named)))"
        case .failed(let failure):
            return Self.describe(failure) + (cached.map { " Using \($0)." } ?? "")
        case .emptyList:
            return "The server sent an empty list." + (cached.map { " Using \($0)." } ?? "")
        }
    }

    /// Offline is expected and quiet; the other failures need the user.
    private var statusIsProblem: Bool {
        switch sync.status {
        case .failed(.offline), .needsCredentials, .idle, .syncing, .synced: false
        case .failed, .emptyList: true
        }
    }

    static func describe(_ failure: WordsClient.Failure) -> String {
        switch failure {
        case .unauthorized: "Wrong username or password."
        case .offline: "Can't reach the server."
        case .badURL: "That isn't a valid http(s) URL."
        case .badResponse(let status): "The server answered \(status)."
        }
    }
}
