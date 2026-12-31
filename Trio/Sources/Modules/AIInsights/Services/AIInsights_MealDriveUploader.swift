import Foundation
import Observation

extension AIInsights {
    /// The Google Drive connection of this phone and the upload that may be running.
    @MainActor @Observable final class MealDriveUploader {
        static let shared = MealDriveUploader()

        private enum Key {
            static let refreshToken = "ai_drive_refresh_token"
            static let account = "ai_drive_account"
            static let folder = "ai_drive_folder"
            static let automatic = "ai_drive_automatic"
            static let therapyData = "ai_drive_therapy_data"
            static let lastUpload = "ai_drive_last_upload"
        }

        /// Automatic uploads are at least this far apart.
        private static let automaticInterval: TimeInterval = 15 * 60

        /// Email address of the connected account, nil when Drive is not connected.
        private(set) var account: String?
        /// Set while an upload runs. The total is 0 until it is known.
        private(set) var progress: (done: Int, total: Int)?
        private(set) var lastUpload: Date?
        var errorMessage: String?

        var isAutomatic: Bool {
            didSet { defaults.set(isAutomatic, forKey: Key.automatic) }
        }

        var includesTherapyData: Bool {
            didSet { defaults.set(includesTherapyData, forKey: Key.therapyData) }
        }

        @ObservationIgnored private let defaults: UserDefaults

        /// Not synchronized, so other devices do not get this connection.
        private static let tokenStore = GoogleTokenStore(
            load: { BaseKeychain(synchronizable: false).getValue(String.self, forKey: Key.refreshToken) },
            save: { token in
                let keychain = BaseKeychain(synchronizable: false)
                if let token {
                    keychain.setValue(token, forKey: Key.refreshToken)
                } else {
                    keychain.removeObject(forKey: Key.refreshToken)
                }
            }
        )

        private init(defaults: UserDefaults = .standard) {
            self.defaults = defaults
            account = defaults.string(forKey: Key.account)
            lastUpload = defaults.object(forKey: Key.lastUpload) as? Date
            isAutomatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
            includesTherapyData = defaults.bool(forKey: Key.therapyData)
        }

        // MARK: - Connection

        func signInRequest() throws -> GoogleSignInRequest {
            guard let clientID = GoogleClientID.bundled else { throw GoogleDriveError.notConfigured }
            return GoogleSignInRequest(clientID: clientID)
        }

        func connect(_ request: GoogleSignInRequest, callback: URL) async throws {
            let session = Self.makeSession(automatic: false)
            defer { session.finishTasksAndInvalidate() }
            let client = try Self.makeClient(session: session)
            try await client.authorization.signIn(request, callback: callback)
            let email = try? await client.accountEmail()
            setAccount(email ?? "Google Drive")
            errorMessage = nil
        }

        func disconnect() async {
            setAccount(nil)
            let session = Self.makeSession(automatic: false)
            defer { session.finishTasksAndInvalidate() }
            await (try? Self.makeClient(session: session))?.authorization.signOut()
        }

        private func setAccount(_ email: String?) {
            account = email
            defaults.set(email, forKey: Key.account)
        }

        // MARK: - Upload

        /// - Parameter automatic: Only when it is switched on and due, only over Wi-Fi, and without reporting a lost connection.
        func upload(automatic: Bool) async {
            guard account != nil, progress == nil else { return }
            if automatic {
                guard isAutomatic, Date().timeIntervalSince(lastUpload ?? .distantPast) > Self.automaticInterval else { return }
            }
            progress = (0, 0)
            errorMessage = nil
            let session = Self.makeSession(automatic: automatic)
            defer {
                session.finishTasksAndInvalidate()
                progress = nil
            }
            do {
                let client = try Self.makeClient(session: session)
                let sync = try await MealDriveSync(client: client, rootID: rootFolder(client))
                let research = includesTherapyData ? await MealResearchSource.records() : nil
                try await Task.detached(priority: .utility) {
                    try await Self.run(sync, research: research) { done, total in
                        await self.show(done, of: total)
                    }
                }.value
                lastUpload = Date()
                defaults.set(lastUpload, forKey: Key.lastUpload)
            } catch {
                debug(.storage, "FoodFinder Google Drive upload stopped: \(error)")
                if error as? GoogleDriveError == .signedOut { setAccount(nil) }
                if automatic, !Self.needsAttention(error) { return }
                errorMessage = Self.message(for: error)
            }
        }

        private func show(_ done: Int, of total: Int) {
            progress = (done, total)
        }

        /// The folder of this installation. A new installation starts a new folder, so an empty app never replaces earlier data.
        private func rootFolder(_ client: GoogleDriveClient) async throws -> String {
            if let id = defaults.string(forKey: Key.folder), try await client.hasFolder(id) { return id }
            let id = try await MealDriveSync.createRoot(client: client)
            defaults.set(id, forKey: Key.folder)
            return id
        }

        nonisolated private static func run(
            _ sync: MealDriveSync,
            research: [MealResearchRecord]?,
            progress: (Int, Int) async -> Void
        ) async throws {
            let options = MealGalleryExport.Options(includePhotos: true, includeVideos: true)
            try await sync.run(
                contents: { uploaded in
                    MealGalleryExport.contents(
                        meals: MealGalleryExport.collectMeals(store: .shared, defaults: .standard),
                        inputs: MealInputStore.shared.inputs(),
                        inputStore: .shared,
                        store: .shared,
                        options: options,
                        uploaded: uploaded
                    )
                },
                documents: { contents in
                    try MealGalleryExport.documents(
                        for: contents,
                        research: research,
                        exportedAt: nil,
                        timeZone: options.timeZone
                    )
                },
                progress: progress
            )
        }

        private static func makeSession(automatic: Bool) -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.allowsExpensiveNetworkAccess = !automatic
            configuration.allowsConstrainedNetworkAccess = !automatic
            return URLSession(configuration: configuration)
        }

        private static func makeClient(session: URLSession) throws -> GoogleDriveClient {
            guard let clientID = GoogleClientID.bundled else { throw GoogleDriveError.notConfigured }
            let authorization = GoogleAuthorization(clientID: clientID, store: tokenStore, session: session)
            return GoogleDriveClient(authorization: authorization, session: session)
        }

        // MARK: - Errors

        /// Problems that do not go away by themselves.
        private static func needsAttention(_ error: Error) -> Bool {
            [GoogleDriveError.signedOut, .storageFull].contains(error as? GoogleDriveError)
        }

        static func message(for error: Error) -> String {
            switch error {
            case GoogleDriveError.notConfigured:
                return String(localized: "This build has no access to Google Drive.", comment: "FoodFinder Google Drive error")
            case GoogleDriveError.signInFailed:
                return String(
                    localized: "Google Drive was not connected. Allow access to Google Drive and try again.",
                    comment: "FoodFinder Google Drive error"
                )
            case GoogleDriveError.signedOut:
                return String(localized: "The connection has expired. Connect Google Drive again.", comment: "FoodFinder Google Drive error")
            case GoogleDriveError.storageFull:
                return String(localized: "Your Google Drive is full.", comment: "FoodFinder Google Drive error")
            case is URLError:
                return String(
                    localized: "The connection was lost. The next upload continues where this one stopped.",
                    comment: "FoodFinder Google Drive error"
                )
            default:
                return String(localized: "The upload did not finish. Try again later.", comment: "FoodFinder Google Drive error")
            }
        }
    }
}
