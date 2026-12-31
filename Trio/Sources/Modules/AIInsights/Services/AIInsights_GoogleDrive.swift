import CryptoKit
import Foundation

extension AIInsights {
    enum GoogleDriveError: Error, Equatable {
        /// This build has no Google client ID.
        case notConfigured
        case signInFailed
        /// Access was withdrawn or expired, so the user has to connect again.
        case signedOut
        case storageFull
        /// Worth another try: a busy server or an access token that just expired.
        case temporary(Int)
        case server(Int)
    }

    /// The iOS OAuth client of this app, from `GOOGLE_DRIVE_CLIENT_ID` in Config.xcconfig. It is tied to the bundle ID and is not a secret.
    struct GoogleClientID: Equatable, Sendable {
        private static let suffix = ".apps.googleusercontent.com"

        let value: String

        init?(_ raw: String?) {
            let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.hasSuffix(Self.suffix), value.count > Self.suffix.count else { return nil }
            self.value = value
        }

        static var bundled: GoogleClientID? {
            GoogleClientID(Bundle.main.object(forInfoDictionaryKey: "GoogleDriveClientID") as? String)
        }

        var callbackScheme: String { "com.googleusercontent.apps." + value.dropLast(Self.suffix.count) }
        var redirectURI: String { callbackScheme + ":/oauth2redirect" }
    }

    /// One sign-in attempt: an authorization code with PKCE, because an app cannot keep a client secret.
    struct GoogleSignInRequest: Sendable {
        /// Only the files this app puts in Drive.
        static let scope = "https://www.googleapis.com/auth/drive.file"

        let clientID: GoogleClientID
        let verifier: String
        let state: String

        init(
            clientID: GoogleClientID,
            verifier: String = GoogleSignInRequest.randomToken(),
            state: String = GoogleSignInRequest.randomToken()
        ) {
            self.clientID = clientID
            self.verifier = verifier
            self.state = state
        }

        var challenge: String {
            Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        }

        var url: URL {
            var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: clientID.value),
                URLQueryItem(name: "redirect_uri", value: clientID.redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scope),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "prompt", value: "select_account")
            ]
            return components.url!
        }

        func code(from callback: URL) throws -> String {
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard value("state") == state, let code = value("code"), !code.isEmpty else { throw GoogleDriveError.signInFailed }
            return code
        }

        static func randomToken() -> String {
            base64URL(Data((0 ..< 32).map { _ in UInt8.random(in: .min ... .max) }))
        }

        private static func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    /// Where the refresh token is kept.
    struct GoogleTokenStore: Sendable {
        var load: @Sendable () -> String?
        var save: @Sendable (String?) -> Void
    }

    /// Exchanges and refreshes the tokens of the connected account.
    actor GoogleAuthorization {
        private struct TokenResponse: Decodable {
            var access_token: String
            var expires_in: Double
            var refresh_token: String?
            var scope: String?
        }

        private let clientID: GoogleClientID
        private let store: GoogleTokenStore
        private let session: URLSession
        private let endpoint: URL
        private var access: (token: String, expires: Date)?

        init(
            clientID: GoogleClientID,
            store: GoogleTokenStore,
            session: URLSession,
            endpoint: URL = URL(string: "https://oauth2.googleapis.com")!
        ) {
            self.clientID = clientID
            self.store = store
            self.session = session
            self.endpoint = endpoint
        }

        func signIn(_ request: GoogleSignInRequest, callback: URL) async throws {
            let response = try await token([
                "grant_type": "authorization_code",
                "code": request.code(from: callback),
                "code_verifier": request.verifier,
                "redirect_uri": clientID.redirectURI
            ])
            // Google lets the user untick the Drive permission and still finish signing in.
            guard let refreshToken = response.refresh_token,
                  response.scope?.split(separator: " ").contains(Substring(GoogleSignInRequest.scope)) == true
            else { throw GoogleDriveError.signInFailed }
            store.save(refreshToken)
        }

        func accessToken() async throws -> String {
            if let access, access.expires > Date() { return access.token }
            guard let refreshToken = store.load() else { throw GoogleDriveError.signedOut }
            return try await token(["grant_type": "refresh_token", "refresh_token": refreshToken]).access_token
        }

        func forgetAccessToken() {
            access = nil
        }

        /// Withdraws the permission at Google too. Without a connection the token is still removed here.
        func signOut() async {
            if let refreshToken = store.load() {
                _ = try? await post("revoke", ["token": refreshToken])
            }
            access = nil
            store.save(nil)
        }

        private func token(_ fields: [String: String]) async throws -> TokenResponse {
            let (data, status) = try await post("token", fields.merging(["client_id": clientID.value]) { value, _ in value })
            switch status {
            case 200:
                let response = try JSONDecoder().decode(TokenResponse.self, from: data)
                access = (response.access_token, Date().addingTimeInterval(response.expires_in - 60))
                return response
            case 400 ..< 500 where status != 429:
                throw fields["refresh_token"] == nil ? GoogleDriveError.signInFailed : .signedOut
            default:
                throw GoogleDriveError.temporary(status)
            }
        }

        private func post(_ path: String, _ fields: [String: String]) async throws -> (Data, Int) {
            var request = URLRequest(url: endpoint.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            request.httpBody = Data(
                fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
                    .joined(separator: "&").utf8
            )
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// The few Drive calls the meal upload needs. Files are streamed from disk, so a video is never loaded into memory.
    struct GoogleDriveClient: Sendable {
        struct RemoteFile: Decodable, Sendable {
            var id: String
            var size: String?
            var md5Checksum: String?
            var appProperties: [String: String]?
            var trashed: Bool?
        }

        /// Where a file belongs. `properties` are only visible to this app and are used to find it again.
        struct Destination: Encodable, Sendable {
            var name: String
            var mimeType: String
            var parents: [String]?
            var appProperties: [String: String]?
        }

        static let folderType = "application/vnd.google-apps.folder"

        let authorization: GoogleAuthorization
        let session: URLSession
        var endpoint = URL(string: "https://www.googleapis.com")!
        /// Seconds before each new attempt after a temporary failure.
        var retryDelays: [Double] = [1, 4]

        func accountEmail() async throws -> String? {
            struct About: Decodable {
                struct User: Decodable { var emailAddress: String? }
                var user: User
            }
            let about: About = try await get("drive/v3/about", ["fields": "user(emailAddress)"])
            return about.user.emailAddress
        }

        /// False when the folder was deleted or belongs to another account.
        func hasFolder(_ id: String) async throws -> Bool {
            do {
                let file: RemoteFile = try await get("drive/v3/files/\(id)", ["fields": "id,trashed"])
                return file.trashed != true
            } catch GoogleDriveError.server(404) {
                return false
            }
        }

        func createFolder(_ destination: Destination) async throws -> String {
            let body = try JSONEncoder().encode(destination)
            return try await retrying {
                var request = try await request("drive/v3/files", ["fields": "id"])
                request.httpMethod = "POST"
                request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
                let (data, _) = try await check(session.data(for: request))
                return try JSONDecoder().decode(RemoteFile.self, from: data).id
            }
        }

        /// Every file and folder with this app property that is not in the bin.
        func files(where property: String, is value: String) async throws -> [RemoteFile] {
            struct Page: Decodable {
                var nextPageToken: String?
                var files: [RemoteFile]
            }
            var files: [RemoteFile] = []
            var token: String?
            repeat {
                var query = [
                    "q": "appProperties has { key='\(property)' and value='\(value)' } and trashed = false",
                    "fields": "nextPageToken,files(id,size,md5Checksum,appProperties)",
                    "pageSize": "1000"
                ]
                query["pageToken"] = token
                let page: Page = try await get("drive/v3/files", query)
                files += page.files
                token = page.nextPageToken
            } while token != nil
            return files
        }

        /// Creates the file, or replaces the content of the file with the ID `existing`.
        func upload(_ content: ZipStore.Content, to destination: Destination, replacing existing: String?) async throws {
            var metadata = destination
            if existing != nil { metadata.parents = nil }
            let body = try JSONEncoder().encode(metadata)
            try await retrying {
                var start = try await request(
                    "upload/drive/v3/files" + (existing.map { "/" + $0 } ?? ""),
                    ["uploadType": "resumable", "fields": "id"]
                )
                start.httpMethod = existing == nil ? "POST" : "PATCH"
                start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                start.setValue(destination.mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
                start.httpBody = body
                let (_, started) = try await check(session.data(for: start))
                guard let location = started.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else {
                    throw GoogleDriveError.server(started.statusCode)
                }
                var send = URLRequest(url: location)
                send.httpMethod = "PUT"
                send.setValue(destination.mimeType, forHTTPHeaderField: "Content-Type")
                switch content {
                case let .data(data): _ = try await check(session.upload(for: send, from: data))
                case let .file(url): _ = try await check(session.upload(for: send, fromFile: url))
                }
            }
        }

        private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
            try await retrying {
                let (data, _) = try await check(session.data(for: request(path, query)))
                return try JSONDecoder().decode(T.self, from: data)
            }
        }

        private func request(_ path: String, _ query: [String: String]) async throws -> URLRequest {
            var components = URLComponents(url: endpoint.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            var request = URLRequest(url: components.url!)
            try await request.setValue("Bearer " + authorization.accessToken(), forHTTPHeaderField: "Authorization")
            return request
        }

        private func check(_ result: (Data, URLResponse)) async throws -> (Data, HTTPURLResponse) {
            guard let response = result.1 as? HTTPURLResponse else { throw GoogleDriveError.temporary(0) }
            switch response.statusCode {
            case 200 ..< 300:
                return (result.0, response)
            case 401:
                await authorization.forgetAccessToken()
                throw GoogleDriveError.temporary(401)
            case 403:
                let reasons = Self.reasons(in: result.0)
                if reasons.contains("storageQuotaExceeded") { throw GoogleDriveError.storageFull }
                if !reasons.isDisjoint(with: ["rateLimitExceeded", "userRateLimitExceeded"]) { throw GoogleDriveError.temporary(403) }
                throw GoogleDriveError.server(403)
            case 429,
                 500 ..< 600:
                throw GoogleDriveError.temporary(response.statusCode)
            default:
                throw GoogleDriveError.server(response.statusCode)
            }
        }

        private func retrying<T>(_ operation: () async throws -> T) async throws -> T {
            for delay in retryDelays {
                do {
                    return try await operation()
                } catch GoogleDriveError.temporary {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
            return try await operation()
        }

        private static func reasons(in data: Data) -> Set<String> {
            struct Body: Decodable {
                struct Failure: Decodable { var errors: [Reason]? }
                struct Reason: Decodable { var reason: String? }
                var error: Failure
            }
            let body = try? JSONDecoder().decode(Body.self, from: data)
            return Set((body?.error.errors ?? []).compactMap(\.reason))
        }
    }
}
