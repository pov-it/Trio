import CryptoKit
import Foundation

extension AIInsights {
    /// One saved meal for research: what FoodFinder estimated, what was entered and dosed, and how glucose responded.
    struct MealResearchRecord: Encodable, Sendable {
        static let schemaVersion = 1

        var schemaVersion = MealResearchRecord.schemaVersion
        /// The whole glucose curve and the outcome are in `event`; until then the record is still updated.
        var isComplete: Bool
        var event: MealEvent
        /// Ingredients of the FoodFinder analysis, as they are in the meal gallery when the record is made.
        var items: [EncodedItem]

        init(event: MealEvent, items: [EncodedItem]) {
            self.event = event
            self.items = items
            isComplete = event.curve != nil && event.outcome != nil
        }

        static func make(events: [MealEvent], gallery: [MealGalleryStore.GalleryItem]) -> [MealResearchRecord] {
            let itemsByID = Dictionary(gallery.map { ($0.id, $0.items) }, uniquingKeysWith: { first, _ in first })
            return events.map { event in
                let snapshots = event.meal.foodResultID.flatMap { itemsByID[$0] } ?? []
                return MealResearchRecord(event: event, items: snapshots.map { ExportItem(snapshot: $0).encoded })
            }
        }
    }

    /// A `MealResearchRecord` as a Nightscout note.
    ///
    /// It has no top-level carbs or insulin, so no reader counts the meal twice. Uploading the same meal again
    /// replaces its note: Nightscout matches `identifier` (older versions the time and type), Nocturne `syncIdentifier`.
    struct MealResearchTreatment: Encodable, Sendable {
        var eventType = "Note"
        var enteredBy = NightscoutTreatment.local
        var createdAt: Date
        var notes: String
        var identifier: String
        var syncIdentifier: String
        var foodFinder: MealResearchRecord

        init(record: MealResearchRecord) {
            createdAt = record.event.mealTime
            notes = "FoodFinder: " + String(record.event.meal.name.prefix(120))
            identifier = record.event.id.uuidString
            syncIdentifier = identifier
            foodFinder = record
        }

        private enum CodingKeys: String, CodingKey {
            case eventType
            case enteredBy
            case createdAt = "created_at"
            case notes
            case identifier
            case syncIdentifier
            case foodFinder
        }
    }

    /// Which version of each meal the configured site has.
    struct MealResearchUploadLog: Codable, Equatable {
        static let fileName = "nightscout-uploads.json"

        /// Hash of the site URL. Another site starts with an empty log, so it receives the whole history.
        private(set) var site: String
        private(set) var fingerprints: [String: String] = [:]

        init(siteURL: String) {
            site = Self.hash(Data(siteURL.utf8))
        }

        static func fingerprint(_ event: MealEvent) -> String? {
            (try? MealEventStore.makeEncoder().encode(event)).map(hash)
        }

        /// Events the site does not have in their current state. A meal deleted before it was uploaded is left out.
        func pending(in events: [MealEvent]) -> [MealEvent] {
            events.filter { event in
                let uploaded = fingerprints[event.id.uuidString]
                if uploaded == nil, event.carbLink.status == .deleted { return false }
                guard let current = Self.fingerprint(event) else { return false }
                return uploaded != current
            }
        }

        mutating func markUploaded(_ events: [MealEvent]) {
            for event in events {
                fingerprints[event.id.uuidString] = Self.fingerprint(event)
            }
        }

        static func load(siteURL: String, directory: URL) -> MealResearchUploadLog {
            let empty = MealResearchUploadLog(siteURL: siteURL)
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
                  let log = try? JSONDecoder().decode(MealResearchUploadLog.self, from: data),
                  log.site == empty.site
            else { return empty }
            return log
        }

        func save(directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
        }

        private static func hash(_ data: Data) -> String {
            SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    enum MealResearchSource {
        private static let analysisBatch = 40

        /// Every recorded meal, after the curve and outcome of meals that are now complete have been stored.
        static func events(now: Date = Date()) async -> [MealEvent] {
            let recorder = MealEventRecorder.shared
            await recorder.waitUntilIdle()
            let events = await recorder.allEvents()
            let missing = events.filter { event in
                let age = now.timeIntervalSince(event.mealTime)
                return event.carbLink.status != .deleted
                    && age >= MealOutcomeEngine.finalAfter
                    && age < MealResponseLoader.recomputeLookback
                    && MealOutcomeEngine.cached(event) == nil
            }
            guard !missing.isEmpty else { return events }
            for batch in missing.chunks(ofCount: analysisBatch) {
                _ = await MealResponseLoader.computeAndStore(batch, now: now)
            }
            await recorder.waitUntilIdle()
            return await recorder.allEvents()
        }

        static func records(now: Date = Date()) async -> [MealResearchRecord] {
            let kept = await Self.events(now: now).filter { $0.carbLink.status != .deleted }
            return MealResearchRecord.make(events: kept, gallery: MealGalleryStore.shared.loadIndex())
        }
    }
}
