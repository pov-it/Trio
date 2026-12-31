import CryptoKit
import Foundation

extension AIInsights {
    /// Brings one Drive folder up to date with the meals on this phone. The files have the same names as in the export ZIP.
    ///
    /// Drive itself is asked what is already there, so an interrupted upload continues where it stopped.
    struct MealDriveSync: Sendable {
        /// App properties on every uploaded file: the main folder and the path inside it.
        static let rootProperty = "root"
        static let pathProperty = "path"

        let client: GoogleDriveClient
        let rootID: String

        static func createRoot(client: GoogleDriveClient, date: Date = Date(), timeZone: TimeZone = .current) async throws -> String {
            let day = MealGalleryExport.formatTimestamp(date, timeZone: timeZone).prefix(10)
            return try await client.createFolder(.init(name: "Trio FoodFinder \(day)", mimeType: GoogleDriveClient.folderType))
        }

        /// - Parameters:
        ///   - contents: Collects the meals, given the paths that are already in Drive.
        ///   - documents: Makes the JSON and CSV files. They go last, so they never name a photo or video that is not there.
        ///   - progress: Number of uploaded files and the total.
        func run(
            contents makeContents: (Set<String>) -> MealGalleryExport.Contents,
            documents makeDocuments: (MealGalleryExport.Contents) throws -> [MealGalleryExport.Entry],
            progress: (Int, Int) async -> Void
        ) async throws {
            var remote: [String: GoogleDriveClient.RemoteFile] = [:]
            for file in try await client.files(where: Self.rootProperty, is: rootID) {
                guard let path = file.appProperties?[Self.pathProperty] else { continue }
                remote[path] = remote[path] ?? file
            }

            var contents = makeContents(Set(remote.keys))
            let pending = contents.media.filter { entry in
                guard let size = remote[entry.name]?.size else { return true }
                return entry.content.size.map(String.init) != size
            }
            var missing: Set<String> = []
            for (index, entry) in pending.enumerated() {
                await progress(index, pending.count)
                // An old video may have been removed for space since the meals were collected.
                guard entry.content.size != nil else {
                    if remote[entry.name] == nil { missing.insert(entry.name) }
                    continue
                }
                try await upload(entry, remote: &remote)
            }
            await progress(pending.count, pending.count)

            contents.forget(missing)
            for entry in try makeDocuments(contents) {
                let checksum = try Insecure.MD5.hash(data: entry.content.load()).map { String(format: "%02x", $0) }.joined()
                guard remote[entry.name]?.md5Checksum != checksum else { continue }
                try await upload(entry, remote: &remote)
            }
        }

        private func upload(_ entry: MealGalleryExport.Entry, remote: inout [String: GoogleDriveClient.RemoteFile]) async throws {
            var parts = entry.name.split(separator: "/").map(String.init)
            let name = parts.removeLast()
            var parent = rootID
            var path = ""
            for part in parts {
                path += path.isEmpty ? part : "/" + part
                if let folder = remote[path] {
                    parent = folder.id
                } else {
                    parent = try await client.createFolder(
                        destination(name: part, path: path, parent: parent, mimeType: GoogleDriveClient.folderType)
                    )
                    remote[path] = .init(id: parent)
                }
            }
            try await client.upload(
                entry.content,
                to: destination(name: name, path: entry.name, parent: parent, mimeType: Self.mimeType(of: name)),
                replacing: remote[entry.name]?.id
            )
        }

        private func destination(name: String, path: String, parent: String, mimeType: String) -> GoogleDriveClient.Destination {
            .init(
                name: name,
                mimeType: mimeType,
                parents: [parent],
                appProperties: [Self.rootProperty: rootID, Self.pathProperty: path]
            )
        }

        static func mimeType(of name: String) -> String {
            switch (name as NSString).pathExtension {
            case "jpg": return "image/jpeg"
            case "mov": return "video/quicktime"
            case "mp4": return "video/mp4"
            case "json": return "application/json"
            case "csv": return "text/csv"
            default: return "application/octet-stream"
            }
        }
    }
}
