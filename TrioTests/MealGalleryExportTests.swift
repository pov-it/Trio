//
//  MealGalleryExportTests.swift
//  TrioTests
//
//  Checks the FoodFinder meal ZIP export: schema, CSV, ZIP entries, and that
//  glucose / token field names are never written.
//

import XCTest
@testable import Trio

final class MealGalleryExportTests: XCTestCase {
    func testJSONAndCSVContainStoredMacrosAndSources() throws {
        let citation = AIInsights.FoodSourceCitation(
            id: "usda-1",
            source: .usda,
            domain: "usda",
            url: nil,
            score: 0.9,
            title: "Oats",
            carbs: 60,
            fat: 7,
            protein: 13,
            fiber: 8,
            calories: 380,
            referenceGrams: 100
        )
        let snapshot = AIInsights.GalleryFoodSnapshot(
            name: "Oats",
            portion: "50 g",
            carbs: 30,
            fat: 3.5,
            protein: 6.5,
            fiber: 4,
            calories: 190,
            portionMultiplier: 0.5,
            basisUnit: .gram,
            source: .usda,
            citations: [citation],
            barcode: "12345678"
        )
        let item = AIInsights.MealGalleryStore.GalleryItem(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            date: Date(timeIntervalSince1970: 1_703_764_800),
            mealName: "Oatmeal",
            totalCarbs: 30,
            thumbnailFilename: "11111111-1111-1111-1111-111111111111.jpg",
            totalFat: 3.5,
            totalProtein: 6.5,
            totalFiber: 4,
            totalCalories: 190,
            tags: ["breakfast"],
            mealSlot: .breakfast,
            items: [snapshot],
            mealPortionMultiplier: 1
        )
        let meal = AIInsights.MealGalleryExport.makeMeal(
            from: item,
            origin: "gallery",
            usage: ["oatmeal": 4],
            bolusedIDs: [item.id]
        )
        XCTAssertEqual(meal.savedMealUsageCount, 4)
        XCTAssertTrue(meal.bolused)
        XCTAssertEqual(meal.items.first?.sources.first?.id, "usda")
        XCTAssertEqual(meal.items.first?.sources.first?.carbs, 60)

        let timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let document = AIInsights.ExportDocument(
            schemaVersion: 1,
            exportedAt: AIInsights.MealGalleryExport.formatTimestamp(
                Date(timeIntervalSince1970: 1_703_764_800),
                timeZone: timeZone
            ),
            meals: [meal.encoded(timeZone: timeZone)]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(document)
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertTrue(text.contains("\"schema_version\":1"))
        XCTAssertTrue(text.contains("Oatmeal"))
        XCTAssertTrue(text.contains("saved_meal_usage_count"))
        XCTAssertTrue(text.contains("portion_multiplier"))
        for forbidden in ["glucose", "sgv", "iob", "cob", "insulin", "token", "apiKey", "api_key"] {
            XCTAssertFalse(text.contains(forbidden), "export JSON unexpectedly contained \(forbidden)")
        }

        let csv = String(
            decoding: AIInsights.MealGalleryExport.csvData(rows: [meal], timeZone: timeZone),
            as: UTF8.self
        )
        XCTAssertTrue(csv.contains("schema_version"))
        XCTAssertTrue(csv.contains("Oatmeal"))
        XCTAssertTrue(csv.contains("true"))
        XCTAssertTrue(csv.contains("USDA") || csv.contains("usda"))
    }

    func testZipContainsJSONAndCSVWithoutPhotosWhenDisabled() throws {
        let meal = AIInsights.ExportMeal(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            timestampDate: Date(timeIntervalSince1970: 1_703_764_800),
            title: "Toast",
            description: nil,
            carbs: 20,
            fat: 2,
            protein: 4,
            fiber: 1,
            kcal: 120,
            portionMultiplier: nil,
            tags: [],
            mealSlot: "breakfast",
            bolused: false,
            savedMealUsageCount: 0,
            photoFilename: nil,
            hasPhotoCandidate: false,
            thumbnailFilename: nil,
            origin: "recent",
            items: []
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MealGalleryExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIInsights.MealGalleryStore(
            defaults: UserDefaults(suiteName: "MealGalleryExportTests") ?? .standard,
            directory: directory
        )
        let file = try AIInsights.MealGalleryExport.writeZip(
            meals: [meal],
            store: store,
            options: .init(
                includePhotos: false,
                timeZone: TimeZone(identifier: "Europe/Amsterdam")!,
                now: Date(timeIntervalSince1970: 1_703_764_800)
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertEqual(file.mealCount, 1)
        XCTAssertEqual(file.photoCount, 0)
        let data = try Data(contentsOf: file.url)
        let names = zipStoredNames(in: data)
        XCTAssertEqual(Set(names), ["meals.json", "meals.csv", "items.csv"])
    }

    func testInputsKeepOriginalMediaAndAreExported() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MealInputTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputStore = AIInsights.MealInputStore(directory: directory, preparePhoto: { $0 })
        let input = AIInsights.MealInput(
            mealID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_703_764_800),
            isAddition: false,
            description: "two slices",
            model: "gemini-4-neon",
            photoEngine: nil,
            rawResponse: "{}",
            estimate: []
        )
        inputStore.save(
            input,
            photos: [Data("one".utf8), Data("two".utf8)],
            video: Data("clip".utf8),
            videoMimeType: "video/quicktime"
        )
        let saved = try XCTUnwrap(inputStore.inputs().first)
        XCTAssertEqual(saved.photos.count, 2)
        XCTAssertEqual(saved.videos, ["\(input.id.uuidString).mov"])

        let store = AIInsights.MealGalleryStore(
            defaults: UserDefaults(suiteName: "MealGalleryExportTests") ?? .standard,
            directory: directory
        )
        func names(photos: Bool, videos: Bool) throws -> Set<String> {
            let file = try AIInsights.MealGalleryExport.writeZip(
                meals: [],
                inputs: [saved],
                inputStore: inputStore,
                store: store,
                options: .init(includePhotos: photos, includeVideos: videos)
            )
            return Set(zipStoredNames(in: try Data(contentsOf: file.url)))
        }
        let folder = "inputs/\(input.mealID.uuidString)/"
        let text: Set = ["meals.json", "meals.csv", "items.csv", "inputs.json"]
        XCTAssertEqual(try names(photos: false, videos: false), text)
        XCTAssertEqual(
            try names(photos: true, videos: true),
            text.union((saved.photos + saved.videos).map { folder + $0 })
        )
    }

    func testOldestVideosAreRemovedFirst() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MealInputTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputStore = AIInsights.MealInputStore(directory: directory, maxVideoBytes: 10, preparePhoto: { $0 })
        var inputs: [AIInsights.MealInput] = []
        for index in 0 ..< 3 {
            let input = AIInsights.MealInput(
                mealID: UUID(),
                createdAt: Date(timeIntervalSince1970: Double(index)),
                isAddition: false,
                estimate: []
            )
            inputStore.save(input, photos: [Data("photo".utf8)], video: Data("12345".utf8), videoMimeType: "video/mp4")
            _ = inputStore.inputs()
            Thread.sleep(forTimeInterval: 0.05)
            inputs.append(input)
        }
        let saved = inputStore.inputs()
        XCTAssertEqual(saved.map(\.id), inputs.map(\.id))
        func exists(_ input: AIInsights.MealInput, _ name: String?) -> Bool {
            FileManager.default.fileExists(atPath: inputStore.url(of: name ?? "", mealID: input.mealID).path)
        }
        XCTAssertEqual(saved.map { exists($0, $0.videos.first) }, [false, true, true])
        XCTAssertTrue(saved.allSatisfy { exists($0, $0.photos.first) })
    }

    func testOldSnapshotWithoutCitationsStillDecodes() throws {
        let json = """
        {"name":"Apple","portion":"1","carbs":15,"fat":0,"protein":0,"fiber":3,"calories":60,"portionMultiplier":1}
        """.data(using: .utf8)!
        let snapshot = try JSONDecoder().decode(AIInsights.GalleryFoodSnapshot.self, from: json)
        XCTAssertEqual(snapshot.name, "Apple")
        XCTAssertEqual(snapshot.carbs, 15)
        XCTAssertTrue(snapshot.citations.isEmpty)
        XCTAssertNil(snapshot.source)
    }

    private func zipStoredNames(in data: Data) -> [String] {
        var names: [String] = []
        var offset = 0
        let sig: [UInt8] = [0x50, 0x4b, 0x03, 0x04]
        let bytes = [UInt8](data)
        while offset + 30 <= bytes.count {
            guard Array(bytes[offset ..< offset + 4]) == sig else { break }
            let nameLen = Int(bytes[offset + 26]) | (Int(bytes[offset + 27]) << 8)
            let extraLen = Int(bytes[offset + 28]) | (Int(bytes[offset + 29]) << 8)
            let size = Int(bytes[offset + 18])
                | (Int(bytes[offset + 19]) << 8)
                | (Int(bytes[offset + 20]) << 16)
                | (Int(bytes[offset + 21]) << 24)
            let nameStart = offset + 30
            let nameEnd = nameStart + nameLen
            if nameEnd <= bytes.count, let name = String(bytes: bytes[nameStart ..< nameEnd], encoding: .utf8) {
                names.append(name)
            }
            offset = nameEnd + extraLen + size
        }
        return names
    }
}
