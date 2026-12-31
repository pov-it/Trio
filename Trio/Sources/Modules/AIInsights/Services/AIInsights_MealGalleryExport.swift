//
//  AIInsights_MealGalleryExport.swift
//  Trio
//
//  Builds a thesis-friendly ZIP of the local FoodFinder meal gallery and
//  related saved/recent meals, then hands it to the system share sheet.
//  Only fields that already exist in the on-device store are exported.
//  Glucose and insulin are only included when asked for, in `research.json`;
//  tokens and personal display names never are.
//

import Foundation
import SwiftUI

extension AIInsights {
    enum MealGalleryExport {
        static let schemaVersion = 1
        static let usageCountsKey = "ai_foodfinder_meal_usage"
        static let frequentMealsKey = "ai_foodfinder_frequent"
        static let recentMealsKey = "ai_foodfinder_recent"

        struct Options: Sendable {
            var includePhotos: Bool
            var includeVideos: Bool
            var timeZone: TimeZone
            var now: Date

            init(
                includePhotos: Bool,
                includeVideos: Bool = false,
                timeZone: TimeZone = .current,
                now: Date = Date()
            ) {
                self.includePhotos = includePhotos
                self.includeVideos = includeVideos
                self.timeZone = timeZone
                self.now = now
            }
        }

        struct File: Sendable {
            let url: URL
            let mealCount: Int
            let photoCount: Int
        }

        /// Collects local meals and writes `meals.json`, `meals.csv`, `items.csv`, `inputs.json` and the optional
        /// original photos and videos into a ZIP in the temporary directory.
        static func makeZip(
            options: Options,
            research: [MealResearchRecord]? = nil,
            inputStore: MealInputStore = .shared,
            store: MealGalleryStore = .shared,
            defaults: UserDefaults = .standard
        ) throws -> File {
            let meals = collectMeals(store: store, defaults: defaults)
            return try writeZip(
                meals: meals,
                inputs: inputStore.inputs(),
                inputStore: inputStore,
                research: research,
                store: store,
                options: options
            )
        }

        // MARK: - Collect

        static func collectMeals(
            store: MealGalleryStore,
            defaults: UserDefaults
        ) -> [ExportMeal] {
            let usage = usageCounts(from: defaults)
            let bolusedIDs = bolusedFoodResultIDs()
            let gallery = store.loadIndex()
            var seen = Set(gallery.map(\.id))
            var meals: [ExportMeal] = gallery.map { item in
                makeMeal(
                    from: item,
                    origin: "gallery",
                    usage: usage,
                    bolusedIDs: bolusedIDs
                )
            }

            let extras = loadPersistedResults(key: frequentMealsKey, defaults: defaults)
                + loadPersistedResults(key: recentMealsKey, defaults: defaults)
            for result in extras where !seen.contains(result.id) {
                seen.insert(result.id)
                let origin = originLabel(for: result, frequentKey: frequentMealsKey, defaults: defaults)
                meals.append(
                    makeMeal(
                        from: result,
                        origin: origin,
                        usage: usage,
                        bolusedIDs: bolusedIDs
                    )
                )
            }

            return meals.sorted { $0.timestampDate > $1.timestampDate }
        }

        private static func originLabel(
            for result: FoodAnalysisResult,
            frequentKey: String,
            defaults: UserDefaults
        ) -> String {
            let frequent = loadPersistedResults(key: frequentKey, defaults: defaults)
            return frequent.contains(where: { $0.id == result.id }) ? "saved" : "recent"
        }

        static func usageCounts(from defaults: UserDefaults) -> [String: Int] {
            (defaults.dictionary(forKey: usageCountsKey) as? [String: Int]) ?? [:]
        }

        static func usageCount(_ name: String?, in counts: [String: Int]) -> Int {
            let key = (name ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !key.isEmpty else { return 0 }
            return counts[key] ?? 0
        }

        /// True when a FoodFinder meal event was saved from the bolus calculator
        /// for this analysis id. Only the id is used; therapy values are ignored.
        static func bolusedFoodResultIDs(
            load: () throws -> [UUID] = {
                try MealEventStore.applicationSupport().load().events.compactMap(\.meal.foodResultID)
            }
        ) -> Set<UUID> {
            (try? load()).map(Set.init) ?? []
        }

        private static func loadPersistedResults(key: String, defaults: UserDefaults) -> [FoodAnalysisResult] {
            LossyJSONList.load(FoodAnalysisResult.self, forKey: key, defaults: defaults) ?? []
        }

        // MARK: - Row mapping

        static func makeMeal(
            from item: MealGalleryStore.GalleryItem,
            origin: String,
            usage: [String: Int],
            bolusedIDs: Set<UUID>
        ) -> ExportMeal {
            let exportItems = item.items.map(ExportItem.init(snapshot:))
            return ExportMeal(
                id: item.id,
                timestampDate: item.date,
                title: emptyToNil(item.mealName),
                description: nil,
                carbs: item.totalCarbs,
                fat: item.totalFat,
                protein: item.totalProtein,
                fiber: item.totalFiber,
                kcal: item.totalCalories,
                portionMultiplier: item.mealPortionMultiplier,
                tags: item.tags,
                mealSlot: item.mealSlot.rawValue,
                bolused: bolusedIDs.contains(item.id),
                savedMealUsageCount: usageCount(item.mealName, in: usage),
                photoFilename: nil,
                hasPhotoCandidate: true,
                thumbnailFilename: item.thumbnailFilename,
                origin: origin,
                items: exportItems
            )
        }

        static func makeMeal(
            from result: FoodAnalysisResult,
            origin: String,
            usage: [String: Int],
            bolusedIDs: Set<UUID>
        ) -> ExportMeal {
            ExportMeal(
                id: result.id,
                timestampDate: result.timestamp,
                title: emptyToNil(result.mealName),
                description: {
                    let d = emptyToNil(result.mealDescription)
                    let n = emptyToNil(result.mealName)
                    return d != n ? d : nil
                }(),
                carbs: result.totalCarbs,
                fat: result.totalFat,
                protein: result.totalProtein,
                fiber: result.totalFiber,
                kcal: result.totalCalories,
                portionMultiplier: result.mealPortionMultiplier,
                tags: [],
                mealSlot: MealSlot.from(date: result.timestamp).rawValue,
                bolused: bolusedIDs.contains(result.id),
                savedMealUsageCount: usageCount(result.mealName ?? result.mealDescription, in: usage),
                photoFilename: nil,
                hasPhotoCandidate: result.imageData != nil,
                thumbnailFilename: "\(result.id.uuidString).jpg",
                origin: origin,
                inlinePhoto: result.imageData,
                items: result.items.map(ExportItem.init(item:))
            )
        }

        private static func emptyToNil(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }

        // MARK: - Encode + ZIP

        static func writeZip(
            meals: [ExportMeal],
            inputs: [MealInput] = [],
            inputStore: MealInputStore = .shared,
            research: [MealResearchRecord]? = nil,
            store: MealGalleryStore,
            options: Options
        ) throws -> File {
            let contents = contents(meals: meals, inputs: inputs, inputStore: inputStore, store: store, options: options)
            let stamp = fileStamp(options.now, timeZone: options.timeZone)
            let zipURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("FoodFinder-meals-\(stamp).zip", isDirectory: false)
            removeEarlierExports()
            let documents = try documents(for: contents, research: research, exportedAt: options.now, timeZone: options.timeZone)
            try ZipStore.write(entries: documents + contents.media, to: zipURL)
            return File(url: zipURL, mealCount: contents.rows.count, photoCount: contents.photoCount)
        }

        typealias Entry = (name: String, content: ZipStore.Content)

        /// What one export holds. The ZIP and the Google Drive upload use the same names and documents.
        struct Contents {
            var rows: [ExportMeal]
            var inputs: [EncodedInput]
            /// Original photos and videos.
            var media: [Entry]
            var photoCount: Int

            /// Leaves out media that did not arrive, so the documents only name files that can be opened.
            mutating func forget(_ missing: Set<String>) {
                guard !missing.isEmpty else { return }
                for index in inputs.indices {
                    inputs[index].photos.removeAll(where: missing.contains)
                    inputs[index].videos.removeAll(where: missing.contains)
                }
                for index in rows.indices where rows[index].photoFilename.map(missing.contains) == true {
                    rows[index].photoFilename = nil
                }
            }
        }

        /// - Parameter uploaded: Media that is already at the destination. It stays listed after it was removed from this phone.
        static func contents(
            meals: [ExportMeal],
            inputs: [MealInput],
            inputStore: MealInputStore,
            store: MealGalleryStore,
            options: Options,
            uploaded: Set<String> = []
        ) -> Contents {
            var rows = meals
            var mediaFiles: [Entry] = []
            var photoCount = 0
            let exportedInputs = inputs.map { input in
                func files(_ names: [String], included: Bool) -> [String] {
                    guard included else { return [] }
                    return names.compactMap { name in
                        let url = inputStore.url(of: name, mealID: input.mealID)
                        let path = "inputs/\(input.mealID.uuidString)/\(name)"
                        if FileManager.default.fileExists(atPath: url.path) {
                            mediaFiles.append((path, .file(url)))
                            return path
                        }
                        return uploaded.contains(path) ? path : nil
                    }
                }
                let photos = files(input.photos, included: options.includePhotos)
                photoCount += photos.count
                return EncodedInput(
                    input: input,
                    timestamp: formatTimestamp(input.createdAt, timeZone: options.timeZone),
                    photos: photos,
                    videos: files(input.videos, included: options.includeVideos)
                )
            }
            if options.includePhotos {
                for index in rows.indices {
                    let id = rows[index].id
                    if let original = exportedInputs.first(where: { $0.mealID == id.uuidString })?.photos.first {
                        rows[index].photoFilename = original
                        continue
                    }
                    let name = "photos/\(id.uuidString).jpg"
                    let content: ZipStore.Content
                    if let data = rows[index].inlinePhoto, !data.isEmpty {
                        content = .data(data)
                    } else if let url = store.pictureURL(forMealID: id) {
                        content = .file(url)
                    } else {
                        rows[index].photoFilename = uploaded.contains(name) ? name : nil
                        continue
                    }
                    rows[index].photoFilename = name
                    mediaFiles.append((name, content))
                    photoCount += 1
                }
            }
            return Contents(rows: rows, inputs: exportedInputs, media: mediaFiles, photoCount: photoCount)
        }

        /// The JSON and CSV files. Without `exportedAt` they only change when a meal changes.
        static func documents(
            for contents: Contents,
            research: [MealResearchRecord]?,
            exportedAt: Date?,
            timeZone: TimeZone
        ) throws -> [Entry] {
            let document = ExportDocument(
                schemaVersion: schemaVersion,
                exportedAt: exportedAt.map { formatTimestamp($0, timeZone: timeZone) },
                meals: contents.rows.map { $0.encoded(timeZone: timeZone) }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var entries: [Entry] = try [
                ("meals.json", .data(encoder.encode(document))),
                ("meals.csv", .data(csvData(rows: contents.rows, timeZone: timeZone))),
                ("items.csv", .data(itemsCSVData(rows: contents.rows, timeZone: timeZone)))
            ]
            if !contents.inputs.isEmpty {
                try entries.append(("inputs.json", .data(encoder.encode(contents.inputs))))
            }
            if let research {
                let researchEncoder = JSONCoding.encoder
                researchEncoder.outputFormatting.insert(.sortedKeys)
                try entries.append(("research.json", .data(researchEncoder.encode(research))))
            }
            return entries
        }

        /// An export with videos can be gigabytes, so the previous one does not stay behind in the temporary folder.
        private static func removeEarlierExports() {
            let folder = FileManager.default.temporaryDirectory
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("FoodFinder-meals-") && file.pathExtension == "zip" {
                try? FileManager.default.removeItem(at: file)
            }
        }

        static func formatTimestamp(_ date: Date, timeZone: TimeZone) -> String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
            formatter.timeZone = timeZone
            return formatter.string(from: date)
        }

        private static func fileStamp(_ date: Date, timeZone: TimeZone) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let p = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return String(
                format: "%04d%02d%02d-%02d%02d",
                p.year ?? 0, p.month ?? 0, p.day ?? 0, p.hour ?? 0, p.minute ?? 0
            )
        }

        static func csvData(rows: [ExportMeal], timeZone: TimeZone) -> Data {
            let header = [
                "id",
                "timestamp",
                "title",
                "description",
                "carbs",
                "fat",
                "protein",
                "kcal",
                "fiber",
                "portion_multiplier",
                "sources",
                "bolused",
                "saved_meal_usage_count",
                "photo_filename",
                "origin",
                "meal_slot",
                "schema_version"
            ]
            var lines = [header.joined(separator: ",")]
            for meal in rows {
                let encoded = meal.encoded(timeZone: timeZone)
                let sources = encoded.items
                    .flatMap(\.sources)
                    .map(\.label)
                var uniqueSources: [String] = []
                for label in sources where !uniqueSources.contains(label) {
                    uniqueSources.append(label)
                }
                let fields: [String] = [
                    csvEscape(encoded.id),
                    csvEscape(encoded.timestamp),
                    csvEscape(encoded.title ?? ""),
                    csvEscape(encoded.description ?? ""),
                    csvNumber(encoded.carbs),
                    csvNumber(encoded.fat),
                    csvNumber(encoded.protein),
                    csvNumber(encoded.kcal),
                    csvNumber(encoded.fiber),
                    encoded.portionMultiplier.map(csvNumber) ?? "",
                    csvEscape(uniqueSources.joined(separator: ";")),
                    encoded.bolused ? "true" : "false",
                    String(encoded.savedMealUsageCount),
                    csvEscape(encoded.photoFilename ?? ""),
                    csvEscape(encoded.origin),
                    csvEscape(encoded.mealSlot ?? ""),
                    String(schemaVersion)
                ]
                lines.append(fields.joined(separator: ","))
            }
            let text = lines.joined(separator: "\n") + "\n"
            return Data(text.utf8)
        }

        /// One row per ingredient, keyed by meal id and meal time, for later comparison with glucose curves.
        static func itemsCSVData(rows: [ExportMeal], timeZone: TimeZone) -> Data {
            let header = [
                "meal_id",
                "timestamp",
                "meal_title",
                "item_name",
                "portion",
                "portion_multiplier",
                "carbs",
                "fat",
                "protein",
                "fiber",
                "kcal",
                "barcode",
                "photo_filename"
            ]
            var lines = [header.joined(separator: ",")]
            for meal in rows {
                let encoded = meal.encoded(timeZone: timeZone)
                if meal.items.isEmpty {
                    lines.append([
                        csvEscape(encoded.id),
                        csvEscape(encoded.timestamp),
                        csvEscape(encoded.title ?? ""),
                        "",
                        "",
                        encoded.portionMultiplier.map(csvNumber) ?? "",
                        csvNumber(encoded.carbs),
                        csvNumber(encoded.fat),
                        csvNumber(encoded.protein),
                        csvNumber(encoded.fiber),
                        csvNumber(encoded.kcal),
                        "",
                        csvEscape(encoded.photoFilename ?? "")
                    ].joined(separator: ","))
                    continue
                }
                for item in meal.items {
                    lines.append([
                        csvEscape(encoded.id),
                        csvEscape(encoded.timestamp),
                        csvEscape(encoded.title ?? ""),
                        csvEscape(item.name),
                        csvEscape(item.portion),
                        csvNumber(item.portionMultiplier),
                        csvNumber(item.carbs * item.portionMultiplier),
                        csvNumber(item.fat * item.portionMultiplier),
                        csvNumber(item.protein * item.portionMultiplier),
                        csvNumber(item.fiber * item.portionMultiplier),
                        csvNumber(item.calories * item.portionMultiplier),
                        csvEscape(item.barcode ?? ""),
                        csvEscape(encoded.photoFilename ?? "")
                    ].joined(separator: ","))
                }
            }
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }

        static func csvEscape(_ value: String) -> String {
            if value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }

        static func csvNumber(_ value: Double) -> String {
            if value.isFinite, value.rounded() == value {
                return String(Int(value))
            }
            return String(value)
        }
    }

    // MARK: - Export types

    struct ExportMeal {
        var id: UUID
        var timestampDate: Date
        var title: String?
        var description: String?
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var kcal: Double
        var portionMultiplier: Double?
        var tags: [String]
        var mealSlot: String?
        var bolused: Bool
        var savedMealUsageCount: Int
        var photoFilename: String?
        var hasPhotoCandidate: Bool
        var thumbnailFilename: String?
        var origin: String
        var inlinePhoto: Data? = nil
        var items: [ExportItem]

        func encoded(timeZone: TimeZone) -> EncodedMeal {
            EncodedMeal(
                id: id.uuidString,
                timestamp: MealGalleryExport.formatTimestamp(timestampDate, timeZone: timeZone),
                title: title,
                description: description,
                carbs: carbs,
                fat: fat,
                protein: protein,
                fiber: fiber,
                kcal: kcal,
                portionMultiplier: portionMultiplier,
                tags: tags,
                mealSlot: mealSlot,
                bolused: bolused,
                savedMealUsageCount: savedMealUsageCount,
                photoFilename: photoFilename,
                origin: origin,
                items: items.map(\.encoded)
            )
        }
    }

    struct ExportItem {
        var name: String
        var portion: String
        var portionMultiplier: Double
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        var barcode: String?
        var sources: [ExportSource]

        init(snapshot: GalleryFoodSnapshot) {
            name = snapshot.name
            portion = snapshot.portion
            portionMultiplier = snapshot.portionMultiplier
            carbs = snapshot.carbs
            fat = snapshot.fat
            protein = snapshot.protein
            fiber = snapshot.fiber
            calories = snapshot.calories
            barcode = snapshot.barcode
            sources = ExportSource.list(source: snapshot.source, citations: snapshot.citations)
        }

        init(item: FoodItem) {
            name = item.name
            portion = item.portion
            portionMultiplier = item.portionMultiplier
            carbs = item.carbs
            fat = item.fat
            protein = item.protein
            fiber = item.fiber
            calories = item.calories
            barcode = item.barcode
            sources = ExportSource.list(source: item.source, citations: item.displayCitations)
        }

        var encoded: EncodedItem {
            EncodedItem(
                name: name,
                portion: portion,
                portionMultiplier: portionMultiplier,
                carbs: carbs,
                fat: fat,
                protein: protein,
                fiber: fiber,
                calories: calories,
                barcode: barcode,
                sources: sources
            )
        }
    }

    struct ExportSource: Encodable {
        var id: String
        var label: String
        var carbs: Double?
        var fat: Double?
        var protein: Double?
        var fiber: Double?
        var kcal: Double?
        var referenceGrams: Double?

        enum CodingKeys: String, CodingKey {
            case id, label, carbs, fat, protein, fiber, kcal
            case referenceGrams = "reference_grams"
        }

        static func list(source: FoodSourceID?, citations: [FoodSourceCitation]) -> [ExportSource] {
            if !citations.isEmpty {
                return citations.map { ExportSource($0) }
            }
            if let source {
                return [ExportSource(source: source)]
            }
            return []
        }

        init(_ citation: FoodSourceCitation) {
            id = citation.source.rawValue
            label = citation.badgeTitle
            carbs = citation.carbs
            fat = citation.fat
            protein = citation.protein
            fiber = citation.fiber
            kcal = citation.calories
            referenceGrams = citation.referenceGrams
        }

        init(source: FoodSourceID) {
            id = source.rawValue
            label = source.shortTitle
            carbs = nil
            fat = nil
            protein = nil
            fiber = nil
            kcal = nil
            referenceGrams = nil
        }
    }

    struct ExportDocument: Encodable {
        var schemaVersion: Int
        var exportedAt: String?
        var meals: [EncodedMeal]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case exportedAt = "exported_at"
            case meals
        }
    }

    struct EncodedMeal: Encodable {
        var id: String
        var timestamp: String
        var title: String?
        var description: String?
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var kcal: Double
        var portionMultiplier: Double?
        var tags: [String]
        var mealSlot: String?
        var bolused: Bool
        var savedMealUsageCount: Int
        var photoFilename: String?
        var origin: String
        var items: [EncodedItem]

        enum CodingKeys: String, CodingKey {
            case id, timestamp, title, description, carbs, fat, protein, fiber, kcal, tags, bolused, origin, items
            case portionMultiplier = "portion_multiplier"
            case mealSlot = "meal_slot"
            case savedMealUsageCount = "saved_meal_usage_count"
            case photoFilename = "photo_filename"
        }
    }

    struct EncodedItem: Encodable {
        var name: String
        var portion: String
        var portionMultiplier: Double
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        var barcode: String?
        var sources: [ExportSource]

        enum CodingKeys: String, CodingKey {
            case name, portion, carbs, fat, protein, fiber, calories, barcode, sources
            case portionMultiplier = "portion_multiplier"
        }
    }

    /// A `MealInput` with the paths of its media inside the ZIP. `mealID` matches `id` in `meals.json` and
    /// `foodResultID` in `research.json`.
    struct EncodedInput: Encodable {
        var id: String
        var mealID: String
        var timestamp: String
        var isAddition: Bool
        var description: String?
        var model: String?
        var photoEngine: String?
        var rawResponse: String?
        var estimate: [EncodedItem]
        var photos: [String]
        var videos: [String]

        init(input: MealInput, timestamp: String, photos: [String], videos: [String]) {
            id = input.id.uuidString
            mealID = input.mealID.uuidString
            self.timestamp = timestamp
            isAddition = input.isAddition
            description = input.description
            model = input.model
            photoEngine = input.photoEngine
            rawResponse = input.rawResponse
            estimate = input.estimate.map { ExportItem(snapshot: $0).encoded }
            self.photos = photos
            self.videos = videos
        }

        enum CodingKeys: String, CodingKey {
            case id, timestamp, description, model, estimate, photos, videos
            case mealID = "meal_id"
            case isAddition = "is_addition"
            case photoEngine = "photo_engine"
            case rawResponse = "raw_response"
        }
    }

    // MARK: - ZIP (store method)

    enum ZipStore {
        enum Content {
            case data(Data)
            case file(URL)

            func load() throws -> Data {
                switch self {
                case let .data(data): return data
                case let .file(url): return try Data(contentsOf: url)
                }
            }

            /// Bytes, or nil when the file is gone.
            var size: Int? {
                switch self {
                case let .data(data): return data.count
                case let .file(url): return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue
                }
            }
        }

        enum Failure: Error {
            /// More than 4 GB or 65,535 files, the limits of this ZIP format.
            case tooLarge
        }

        /// Writes one entry at a time, so memory use stays at the size of the largest file.
        static func write(entries: [(name: String, content: Content)], to url: URL) throws {
            guard entries.count <= Int(UInt16.max) else { throw Failure.tooLarge }
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            do {
                try write(entries: entries, to: handle)
                try handle.close()
            } catch {
                try? handle.close()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }

        private static func write(entries: [(name: String, content: Content)], to handle: FileHandle) throws {
            var central = Data()
            var offset = 0
            let dos = dosDateTime(Date())
            for entry in entries {
                try autoreleasepool {
                    let payload = try entry.content.load()
                    let nameData = Data(entry.name.utf8)
                    let end = offset + 30 + nameData.count + payload.count
                    guard end + central.count <= Int(UInt32.max) else { throw Failure.tooLarge }
                    let crc = crc32(payload)
                    let size = UInt32(payload.count)
                    var local = Data()
                    local.append(contentsOf: UInt32(0x0403_4b50).littleEndianBytes)
                    local.append(contentsOf: UInt16(20).littleEndianBytes)
                    local.append(contentsOf: UInt16(0).littleEndianBytes)
                    local.append(contentsOf: UInt16(0).littleEndianBytes)
                    local.append(contentsOf: dos.time.littleEndianBytes)
                    local.append(contentsOf: dos.date.littleEndianBytes)
                    local.append(contentsOf: crc.littleEndianBytes)
                    local.append(contentsOf: size.littleEndianBytes)
                    local.append(contentsOf: size.littleEndianBytes)
                    local.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
                    local.append(contentsOf: UInt16(0).littleEndianBytes)
                    local.append(nameData)
                    try handle.write(contentsOf: local)
                    try handle.write(contentsOf: payload)

                    var dir = Data()
                    dir.append(contentsOf: UInt32(0x0201_4b50).littleEndianBytes)
                    dir.append(contentsOf: UInt16(20).littleEndianBytes)
                    dir.append(contentsOf: UInt16(20).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: dos.time.littleEndianBytes)
                    dir.append(contentsOf: dos.date.littleEndianBytes)
                    dir.append(contentsOf: crc.littleEndianBytes)
                    dir.append(contentsOf: size.littleEndianBytes)
                    dir.append(contentsOf: size.littleEndianBytes)
                    dir.append(contentsOf: UInt16(nameData.count).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: UInt16(0).littleEndianBytes)
                    dir.append(contentsOf: UInt32(0).littleEndianBytes)
                    dir.append(contentsOf: UInt32(offset).littleEndianBytes)
                    dir.append(nameData)
                    central.append(dir)
                    offset = end
                }
            }
            guard offset + central.count <= Int(UInt32.max) else { throw Failure.tooLarge }
            var end = Data()
            end.append(contentsOf: UInt32(0x0605_4b50).littleEndianBytes)
            end.append(contentsOf: UInt16(0).littleEndianBytes)
            end.append(contentsOf: UInt16(0).littleEndianBytes)
            end.append(contentsOf: UInt16(entries.count).littleEndianBytes)
            end.append(contentsOf: UInt16(entries.count).littleEndianBytes)
            end.append(contentsOf: UInt32(central.count).littleEndianBytes)
            end.append(contentsOf: UInt32(offset).littleEndianBytes)
            end.append(contentsOf: UInt16(0).littleEndianBytes)
            try handle.write(contentsOf: central)
            try handle.write(contentsOf: end)
        }

        static func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                let index = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = (crc >> 8) ^ crcTable[index]
            }
            return crc ^ 0xFFFF_FFFF
        }

        private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
            let c = Calendar(identifier: .gregorian)
            let p = c.dateComponents(in: TimeZone.current, from: date)
            let year = UInt16(max((p.year ?? 1980) - 1980, 0))
            let month = UInt16(p.month ?? 1)
            let day = UInt16(p.day ?? 1)
            let hour = UInt16(p.hour ?? 0)
            let minute = UInt16(p.minute ?? 0)
            let second = UInt16((p.second ?? 0) / 2)
            let dosDate = (year << 9) | (month << 5) | day
            let dosTime = (hour << 11) | (minute << 5) | second
            return (dosTime, dosDate)
        }

        private static let crcTable: [UInt32] = {
            (0 ..< 256).map { index -> UInt32 in
                var crc = UInt32(index)
                for _ in 0 ..< 8 {
                    if crc & 1 != 0 {
                        crc = (crc >> 1) ^ 0xEDB8_8320
                    } else {
                        crc >>= 1
                    }
                }
                return crc
            }
        }()
    }
}

private extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: littleEndian, Array.init)
    }
}

// MARK: - Export UI

extension AIInsights {
    struct MealGalleryExportSheet: View {
        @Environment(\.dismiss) private var dismiss
        @State private var includePhotos = true
        @State private var includeVideos = true
        @State private var includeTherapyData = false
        @State private var isWorking = false
        @State private var errorMessage: String?
        @State private var shareItem: ShareFile?

        var body: some View {
            NavigationStack {
                Form {
                    Toggle(
                        String(localized: "Include photos", comment: "FoodFinder meal export include-photos toggle"),
                        isOn: $includePhotos
                    )
                    Toggle(
                        String(localized: "Include videos", comment: "FoodFinder meal export include-videos toggle"),
                        isOn: $includeVideos
                    )
                    Toggle(
                        String(
                            localized: "Include glucose and insulin",
                            comment: "FoodFinder meal export include-therapy-data toggle"
                        ),
                        isOn: $includeTherapyData
                    )
                    Text(
                        String(
                            localized: "Creates a ZIP with your meals and the original input of each estimate, as a copy you can keep.",
                            comment: "FoodFinder meal export explanation"
                        )
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    if let shareItem {
                        ShareLink(item: shareItem.url) {
                            Label(
                                String(localized: "Share ZIP", comment: "FoodFinder meal export share button"),
                                systemImage: "square.and.arrow.up"
                            )
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .navigationTitle(String(localized: "Export meals", comment: "FoodFinder export meals title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", comment: "Cancel button")) {
                            dismiss()
                        }
                        .disabled(isWorking)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isWorking {
                            ProgressView()
                        } else {
                            Button(String(localized: "Export", comment: "FoodFinder meal export confirm")) {
                                runExport()
                            }
                        }
                    }
                }
            }
        }

        private func runExport() {
            isWorking = true
            errorMessage = nil
            let includePhotos = includePhotos
            let includeVideos = includeVideos
            let includeTherapyData = includeTherapyData
            Task.detached(priority: .userInitiated) {
                do {
                    let research = includeTherapyData ? await MealResearchSource.records() : nil
                    let file = try MealGalleryExport.makeZip(
                        options: .init(includePhotos: includePhotos, includeVideos: includeVideos),
                        research: research
                    )
                    DispatchQueue.main.async {
                        isWorking = false
                        shareItem = ShareFile(url: file.url)
                    }
                } catch {
                    var message = String(localized: "Couldn't create the export.", comment: "FoodFinder meal export failure")
                    if case ZipStore.Failure.tooLarge = error {
                        message = String(
                            localized: "The export is larger than 4 GB. Turn off videos and try again.",
                            comment: "FoodFinder meal export too large"
                        )
                    }
                    DispatchQueue.main.async { [message] in
                        isWorking = false
                        errorMessage = message
                    }
                }
            }
        }

        private struct ShareFile: Identifiable {
            let id = UUID()
            let url: URL
        }
    }

}
