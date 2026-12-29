import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Trio

@Suite("Meal gallery filters, groups, and companion-share privacy")
struct MealGalleryShareTests {

    private func amsterdamCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return calendar
    }

    private func date(hour: Int, minute: Int = 0, calendar: Calendar) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 9
        components.day = 21
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    // MARK: - Meal slots (Europe/Amsterdam-friendly local hours)

    @Test("Breakfast is 05:00–10:59 local")
    func breakfastSlot() {
        let calendar = amsterdamCalendar()
        #expect(AIInsights.MealSlot.from(date: date(hour: 5, calendar: calendar), calendar: calendar) == .breakfast)
        #expect(AIInsights.MealSlot.from(date: date(hour: 8, calendar: calendar), calendar: calendar) == .breakfast)
        #expect(AIInsights.MealSlot.from(date: date(hour: 10, minute: 59, calendar: calendar), calendar: calendar) == .breakfast)
        #expect(AIInsights.MealSlot.from(date: date(hour: 4, minute: 59, calendar: calendar), calendar: calendar) != .breakfast)
        #expect(AIInsights.MealSlot.from(date: date(hour: 11, calendar: calendar), calendar: calendar) != .breakfast)
    }

    @Test("Lunch is 11:00–15:59 local")
    func lunchSlot() {
        let calendar = amsterdamCalendar()
        #expect(AIInsights.MealSlot.from(date: date(hour: 11, calendar: calendar), calendar: calendar) == .lunch)
        #expect(AIInsights.MealSlot.from(date: date(hour: 15, minute: 59, calendar: calendar), calendar: calendar) == .lunch)
    }

    @Test("Dinner is 16:00–21:59 local")
    func dinnerSlot() {
        let calendar = amsterdamCalendar()
        #expect(AIInsights.MealSlot.from(date: date(hour: 16, calendar: calendar), calendar: calendar) == .dinner)
        #expect(AIInsights.MealSlot.from(date: date(hour: 19, calendar: calendar), calendar: calendar) == .dinner)
        #expect(AIInsights.MealSlot.from(date: date(hour: 21, minute: 59, calendar: calendar), calendar: calendar) == .dinner)
    }

    @Test("Other is 22:00–04:59 local")
    func otherSlot() {
        let calendar = amsterdamCalendar()
        #expect(AIInsights.MealSlot.from(date: date(hour: 22, calendar: calendar), calendar: calendar) == .other)
        #expect(AIInsights.MealSlot.from(date: date(hour: 23, calendar: calendar), calendar: calendar) == .other)
        #expect(AIInsights.MealSlot.from(date: date(hour: 0, calendar: calendar), calendar: calendar) == .other)
        #expect(AIInsights.MealSlot.from(date: date(hour: 4, calendar: calendar), calendar: calendar) == .other)
    }

    // MARK: - Filters

    private func item(
        name: String,
        date: Date = Date(),
        carbs: Double = 40,
        tags: [String] = [],
        itemNames: [String] = []
    ) -> AIInsights.MealGalleryStore.GalleryItem {
        AIInsights.MealGalleryStore.GalleryItem(
            id: UUID(),
            date: date,
            mealName: name,
            totalCarbs: carbs,
            thumbnailFilename: "\(UUID().uuidString).jpg",
            tags: tags,
            items: itemNames.map {
                AIInsights.GalleryFoodSnapshot(
                    name: $0,
                    portion: "1",
                    carbs: carbs,
                    fat: 0,
                    protein: 0,
                    fiber: 0,
                    calories: 0
                )
            }
        )
    }

    @Test("Name search matches meal title and ingredient names")
    func nameSearch() {
        let stokbrood = item(name: "Halve stokbroodjes", itemNames: ["stokbrood", "kaas"])
        let pasta = item(name: "Pasta", itemNames: ["penne"])
        var filter = AIInsights.GalleryFilter()
        filter.nameQuery = "stokbrood"
        #expect(filter.matches(stokbrood))
        #expect(!filter.matches(pasta))
    }

    @Test("Carb range is inclusive")
    func carbRange() {
        let low = item(name: "Snack", carbs: 12)
        let mid = item(name: "Meal", carbs: 45)
        let high = item(name: "Feast", carbs: 90)
        var filter = AIInsights.GalleryFilter()
        filter.minCarbs = 30
        filter.maxCarbs = 60
        #expect(!filter.matches(low))
        #expect(filter.matches(mid))
        #expect(!filter.matches(high))
    }

    @Test("Date range uses local calendar days")
    func dateRange() {
        let calendar = amsterdamCalendar()
        let start = calendar.startOfDay(for: date(hour: 8, calendar: calendar))
        let inRange = item(name: "In", date: date(hour: 12, calendar: calendar))
        let before = item(name: "Before", date: calendar.date(byAdding: .day, value: -1, to: start)!)
        var filter = AIInsights.GalleryFilter()
        filter.startDate = start
        filter.endDate = start
        #expect(filter.matches(inRange, calendar: calendar))
        #expect(!filter.matches(before, calendar: calendar))
    }

    @Test("Tag filter is case-insensitive OR")
    func tagFilter() {
        let tagged = item(name: "Brood", tags: ["halve stokbroodjes"])
        let other = item(name: "Soep", tags: ["lunch box"])
        var filter = AIInsights.GalleryFilter()
        filter.tags = ["Halve Stokbroodjes"]
        #expect(filter.matches(tagged))
        #expect(!filter.matches(other))
    }

    @Test("Meal-slot filter uses local hour of date")
    func slotFilter() {
        let calendar = amsterdamCalendar()
        let breakfast = item(name: "Eggs", date: date(hour: 8, calendar: calendar))
        let dinner = item(name: "Stamppot", date: date(hour: 19, calendar: calendar))
        var filter = AIInsights.GalleryFilter()
        filter.mealSlot = .breakfast
        #expect(filter.matches(breakfast, calendar: calendar))
        #expect(!filter.matches(dinner, calendar: calendar))
    }

    // MARK: - Index compatibility + bolus reuse

    @Test("Legacy gallery index JSON still decodes")
    func legacyIndexDecodes() throws {
        struct Legacy: Codable {
            let id: UUID
            let date: Date
            let mealName: String?
            let totalCarbs: Double
            let thumbnailFilename: String
        }
        let legacy = Legacy(
            id: UUID(),
            date: Date(),
            mealName: "Toast",
            totalCarbs: 22,
            thumbnailFilename: "toast.jpg"
        )
        let data = try JSONEncoder().encode(legacy)
        let item = try JSONDecoder().decode(AIInsights.MealGalleryStore.GalleryItem.self, from: data)
        #expect(item.mealName == "Toast")
        #expect(item.totalCarbs == 22)
        #expect(item.tags.isEmpty)
        #expect(item.items.isEmpty)
        #expect(item.totalFat == 0)
        #expect(item.canReuseForBolus)
    }

    @Test("Gallery snapshot rebuilds FoodFinder macros for bolus handoff")
    func galleryItemRebuildsMacros() {
        let snapshot = AIInsights.GalleryFoodSnapshot(
            name: "Stokbrood",
            portion: "1 half",
            carbs: 30,
            fat: 4,
            protein: 8,
            fiber: 2,
            calories: 180,
            portionMultiplier: 2
        )
        let item = AIInsights.MealGalleryStore.GalleryItem(
            id: UUID(),
            date: Date(),
            mealName: "Halve stokbroodjes",
            totalCarbs: 60,
            thumbnailFilename: "x.jpg",
            totalFat: 8,
            totalProtein: 16,
            items: [snapshot]
        )
        let result = item.toFoodAnalysisResult()
        #expect(result.totalCarbs == 60)
        #expect(result.totalFat == 8)
        #expect(result.totalProtein == 16)
        #expect(result.items.count == 1)
        #expect(result.items[0].name == "Stokbrood")

        let handoff = AIInsights.FoodBolusHandoff(
            carbs: result.totalCarbs,
            fat: result.totalFat,
            protein: result.totalProtein,
            note: result.items.map(\.name).joined(separator: ", "),
            createdAt: Date(),
            useReducedBolus: AIInsights.foodFinderReducedBolusRecommended(fat: result.totalFat, protein: result.totalProtein)
        )
        #expect(handoff.carbs == 60)
        #expect(handoff.fat == 8)
        #expect(handoff.protein == 16)
        #expect(handoff.note == "Stokbrood")
    }

    @Test("A bolus handoff saved by an earlier version still decodes")
    func legacyHandoffDecodes() throws {
        let json = #"{"carbs":60,"fat":8,"protein":16,"note":"Stokbrood","createdAt":0,"useReducedBolus":false}"#
        let handoff = try JSONDecoder().decode(AIInsights.FoodBolusHandoff.self, from: Data(json.utf8))
        #expect(handoff.carbs == 60)
        #expect(handoff.note == "Stokbrood")
        #expect(handoff.useReducedBolus == false)
        #expect(handoff.foodResultID == nil)
        #expect(handoff.mealKey == nil)
        #expect(handoff.mealName == nil)
        #expect(handoff.fiber == nil)
    }

    @Test("A bolus handoff keeps the analysis it came from")
    func handoffKeepsAnalysis() throws {
        let resultID = UUID()
        let handoff = AIInsights.FoodBolusHandoff(
            carbs: 60,
            fat: 8,
            protein: 16,
            note: "Stokbrood",
            createdAt: Date(timeIntervalSinceReferenceDate: 0),
            useReducedBolus: nil,
            foodResultID: resultID,
            mealKey: "halve stokbroodjes",
            mealName: "Halve stokbroodjes",
            analysisAt: Date(timeIntervalSinceReferenceDate: -60),
            source: "aiCamera",
            photoEngine: "onDevice",
            fiber: 2,
            calories: 180,
            carbLowerRatio: 0.8,
            carbUpperRatio: 1.4
        )
        let decoded = try JSONDecoder().decode(AIInsights.FoodBolusHandoff.self, from: JSONEncoder().encode(handoff))
        #expect(decoded.foodResultID == resultID)
        #expect(decoded.mealKey == "halve stokbroodjes")
        #expect(decoded.mealName == "Halve stokbroodjes")
        #expect(decoded.analysisAt == Date(timeIntervalSinceReferenceDate: -60))
        #expect(decoded.photoEngine == "onDevice")
        #expect(decoded.calories == 180)
        #expect(decoded.carbUpperRatio == 1.4)
    }

    @Test("Manual group names de-duplicate case-insensitively")
    func groupNameCatalog() {
        let suite = "MealGalleryShareTests.groups.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = AIInsights.MealGalleryStore(defaults: defaults)
        #expect(store.addGroupName("halve stokbroodjes") == "halve stokbroodjes")
        #expect(store.addGroupName("Halve Stokbroodjes") == "halve stokbroodjes")
        #expect(store.loadGroupNames() == ["halve stokbroodjes"])
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Saved-meal folders file meals by key and forget them when the folder is deleted")
    func savedMealFolders() {
        let suite = "MealGalleryShareTests.folders.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = AIInsights.SavedMealFolderStore(defaults: defaults)

        #expect(store.addFolder("  Ontbijt ") == "Ontbijt")
        #expect(store.addFolder("ontbijt") == "Ontbijt")
        store.setFolder("Pasta", forMealKey: "pasta pesto")
        store.setFolder("ontbijt", forMealKey: "yoghurt met muesli")
        #expect(store.folderNames() == ["Ontbijt", "Pasta"])
        #expect(store.assignments() == ["pasta pesto": "Pasta", "yoghurt met muesli": "Ontbijt"])

        store.setFolder(nil, forMealKey: "pasta pesto")
        #expect(store.assignments()["pasta pesto"] == nil)
        #expect(store.folderNames() == ["Ontbijt", "Pasta"])

        store.deleteFolder("ONTBIJT")
        #expect(store.folderNames() == ["Pasta"])
        #expect(store.assignments().isEmpty)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Library folders take over saved-meal folders and gallery groups without losing any")
    func libraryFolderMigration() {
        let suite = "MealGalleryShareTests.library.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let saved = AIInsights.SavedMealFolderStore(defaults: defaults)
        saved.setFolder("Pasta", forMealKey: "pasta pesto")
        saved.addFolder("Empty")
        let photographed = item(name: "Pasta Pesto", tags: ["Weekday", "pasta"])
        let unnamed = AIInsights.MealGalleryStore.GalleryItem(
            id: UUID(),
            date: Date(),
            mealName: nil,
            totalCarbs: 20,
            thumbnailFilename: "x.jpg",
            tags: ["Snacks"]
        )

        let store = AIInsights.MealFolderStore(defaults: defaults)
        store.migrateIfNeeded(galleryItems: [photographed, unnamed], galleryGroupNames: ["Party"])

        #expect(store.folderNames() == ["Empty", "Party", "Pasta", "Snacks", "Weekday"])
        #expect(store.folders(forMemberKey: "pasta pesto") == ["Pasta", "Weekday"])
        #expect(store.folders(forMemberKey: AIInsights.MealFolderStore.memberKey(for: unnamed)) == ["Snacks"])
        #expect(saved.assignments() == ["pasta pesto": "Pasta"])

        store.deleteFolder("Snacks")
        store.migrateIfNeeded(galleryItems: [unnamed], galleryGroupNames: [])
        #expect(!store.folderNames().contains("Snacks"))

        store.renameFolder(from: "pasta", to: "Noodles")
        #expect(store.folders(forMemberKey: "pasta pesto") == ["Noodles", "Weekday"])
        store.toggle("Weekday", forMemberKey: "pasta pesto")
        #expect(store.folders(forMemberKey: "pasta pesto") == ["Noodles"])
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Liquid portions are recognised in every spelling FoodFinder stores")
    func liquidPortions() {
        for portion in ["250 ml", "250ml", "1 glass (200 ml)", "33 cl", "0,5 l", "1.5L", "1 liter", "2 litres", "12 fl oz", "per 100 mL"] {
            #expect(AIInsights.DrinkClassifier.isLiquidPortion(portion), "\(portion)")
        }
        for portion in ["150 g", "1 slice", "2 large eggs", "1 lb", "1 bowl", "", "100 gl"] {
            #expect(!AIInsights.DrinkClassifier.isLiquidPortion(portion), "\(portion)")
        }
    }

    @Test("A meal is a drink only when every ingredient is a liquid")
    func drinkMeals() {
        let cola = AIInsights.FoodItem(name: "Cola", portion: "330 ml", carbs: 35, fat: 0, protein: 0, fiber: 0, calories: 139)
        let pizza = AIInsights.FoodItem(name: "Pizza", portion: "2 slices", carbs: 60, fat: 20, protein: 18, fiber: 3, calories: 520)
        var juice = AIInsights.FoodItem(name: "Juice", portion: "1 glass", carbs: 22, fat: 0, protein: 0, fiber: 0, calories: 95)
        #expect(AIInsights.DrinkClassifier.isDrink([cola]))
        #expect(!AIInsights.DrinkClassifier.isDrink([cola, pizza]))
        #expect(!AIInsights.DrinkClassifier.isDrink([juice]))
        juice.basisUnit = .milliliter
        #expect(AIInsights.DrinkClassifier.isDrink([juice, cola]))
        #expect(!AIInsights.DrinkClassifier.isDrink([AIInsights.FoodItem]()))

        let snapshots = [AIInsights.GalleryFoodSnapshot(item: juice), AIInsights.GalleryFoodSnapshot(item: cola)]
        #expect(AIInsights.DrinkClassifier.isDrink(snapshots))
        let decoded = try? JSONDecoder().decode(
            AIInsights.GalleryFoodSnapshot.self,
            from: Data(#"{"name":"Tea","portion":"1 cup","carbs":0,"fat":0,"protein":0,"fiber":0,"calories":0,"portionMultiplier":1}"#.utf8)
        )
        #expect(decoded?.basisUnit == nil)
    }

    @Test("A meal without a photo is never sent to the companion")
    func companionSkipsMealsWithoutPhoto() async throws {
        final class Recorder: AIInsights.MealCompanionTransport, @unchecked Sendable {
            var published: [UUID] = []
            func publish(_ record: AIInsights.SharedMealRecord) async {
                published.append(record.payload.id)
            }
        }
        let suite = "MealGalleryShareTests.photoOnly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let recorder = Recorder()
        let publisher = AIInsights.MealCompanionPublisher(defaults: defaults, transports: [recorder])
        publisher.isShareEnabled = true
        let payload = AIInsights.SharedMealPayload(id: UUID(), date: Date(), mealName: "Soup", thumbnailFilename: nil, carbs: 20)

        publisher.publish(payload: payload, thumbnailJPEG: nil)
        publisher.publish(payload: payload, thumbnailJPEG: Data())
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(recorder.published.isEmpty)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - Companion share privacy

    @Test("Share toggle defaults off")
    func shareDefaultsOff() {
        let suite = "MealGalleryShareTests.share.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        #expect(AIInsights.MealCompanionShareSettings.isEnabled(defaults) == false)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Companion payload JSON is meal-only")
    func payloadAllowList() throws {
        let payload = AIInsights.SharedMealPayload(
            id: UUID(),
            date: Date(),
            mealName: "Halve stokbroodjes",
            thumbnailFilename: "meal.jpg",
            carbs: 42
        )
        #expect(AIInsights.MealSharePrivacy.rejectReason(for: payload) == nil)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        let json = try JSONSerialization.jsonObject(with: data)
        let keys = Set(AIInsights.MealSharePrivacy.objectKeys(in: json))
        #expect(keys.isSubset(of: AIInsights.MealSharePrivacy.allowedKeys))
        #expect(keys.isDisjoint(with: AIInsights.MealSharePrivacy.forbiddenKeys))

        let text = String(decoding: data, as: UTF8.self).lowercased()
        #expect(!text.contains("glucose"))
        #expect(!text.contains("\"iob\""))
        #expect(!text.contains("\"cob\""))
        #expect(!text.contains("nightscout"))
        #expect(!text.contains("token"))
        #expect(!text.contains("insulin"))
    }

    @Test("Privacy walker flags forbidden nested keys")
    func forbiddenKeyWalker() {
        let dirty: [String: Any] = [
            "id": "x",
            "nested": ["glucose": 90, "iob": 1.2]
        ]
        let keys = Set(AIInsights.MealSharePrivacy.objectKeys(in: dirty))
        #expect(keys.contains("glucose"))
        #expect(keys.contains("iob"))
    }

    @Test("Trio therapy App Group is refused as companion suite")
    func refusesTrioAppGroup() {
        let suite = "MealGalleryShareTests.appgroup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set("group.org.nightscout.TEAMID.trio.trio-app-group", forKey: AIInsights.MealCompanionShareSettings.companionAppGroupKey)
        #expect(AIInsights.MealCompanionShareSettings.companionAppGroupIdentifier(defaults) == nil)
        defaults.set("group.org.nightscout.TEAMID.trio.companion-meals", forKey: AIInsights.MealCompanionShareSettings.companionAppGroupKey)
        #expect(AIInsights.MealCompanionShareSettings.companionAppGroupIdentifier(defaults) == "group.org.nightscout.TEAMID.trio.companion-meals")
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Outbox writes meal-only JSON and skips glucose fields")
    func outboxWritesAllowListedJSON() async throws {
        let suite = "MealGalleryShareTests.outbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let transport = AIInsights.SharedMealsOutboxTransport(defaults: defaults, directory: dir)
        let id = UUID()
        let payload = AIInsights.SharedMealPayload(
            id: id,
            date: Date(),
            mealName: "Lunch",
            thumbnailFilename: nil,
            carbs: 33
        )
        await transport.publish(AIInsights.SharedMealRecord(payload: payload, thumbnailJPEG: nil))
        let loaded = transport.loadPayload(id: id)
        #expect(loaded?.mealName == "Lunch")
        #expect(loaded?.carbs == 33)
        let jsonURL = dir.appendingPathComponent("\(id.uuidString).json")
        let text = (try String(contentsOf: jsonURL, encoding: .utf8)).lowercased()
        #expect(!text.contains("glucose"))
        #expect(!text.contains("nightscout"))
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test("CloudKit container is iCloud.org.pov-it.<TEAM>.meals")
    func cloudKitContainerMatchesCompanion() {
        #expect(
            AIInsights.MealCloudKitContract.containerIdentifier(teamID: "Q6QCL8J6FN")
                == "iCloud.org.pov-it.Q6QCL8J6FN.meals"
        )
        #expect(AIInsights.MealCloudKitContract.containerIdentifier(teamID: "TEAMID") == nil)
        #expect(AIInsights.MealCloudKitContract.containerIdentifier(teamID: "$(DEVELOPMENT_TEAM)") == nil)
        #expect(AIInsights.MealCloudKitContract.containerIdentifier(teamID: "  ") == nil)
    }

    @Test("CloudKit Meal / MealFeed contract matches meals-companion")
    func cloudKitRecordContract() {
        #expect(AIInsights.MealCloudKitContract.zoneName == "MealsZone")
        #expect(AIInsights.MealCloudKitContract.mealRecordType == "Meal")
        #expect(AIInsights.MealCloudKitContract.feedRecordType == "MealFeed")
        #expect(AIInsights.MealCloudKitContract.titleKey == "title")
        #expect(AIInsights.MealCloudKitContract.photographedAtKey == "photographedAt")
        #expect(AIInsights.MealCloudKitContract.photoKey == "photo")
        #expect(AIInsights.MealCloudKitContract.ownerDisplayNameKey == "ownerDisplayName")
        #expect(!AIInsights.MealCloudKitContract.mealFieldKeys.contains("carbs"))
        #expect(!AIInsights.MealCloudKitContract.mealFieldKeys.contains("glucose"))
        #expect(!AIInsights.MealCloudKitContract.mealFieldKeys.contains("SharedMeal"))
    }

    @Test("UserDefaults override wins over derived CloudKit container")
    func cloudKitContainerOverride() {
        let suite = "MealGalleryShareTests.ck.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set("iCloud.org.pov-it.EXAMPLE.meals", forKey: AIInsights.MealCompanionShareSettings.cloudKitContainerKey)
        #expect(
            AIInsights.MealCompanionShareSettings.cloudKitContainerIdentifier(defaults)
                == "iCloud.org.pov-it.EXAMPLE.meals"
        )
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("User-visible container never contains TEAM placeholder")
    func displayContainerNeverShowsPlaceholder() {
        let suite = "MealGalleryShareTests.display.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let missingTeam = AIInsights.MealCompanionShareSettings.displayContainerIdentifier(
            defaults,
            signingTeamID: ""
        )
        #expect(missingTeam == "iCloud.org.pov-it.Q6QCL8J6FN.meals")
        #expect(!missingTeam.contains("<TEAM>"))
        #expect(!missingTeam.contains("TEAMID"))
        #expect(!missingTeam.contains("$("))

        let fromSigning = AIInsights.MealCompanionShareSettings.displayContainerIdentifier(
            defaults,
            signingTeamID: "Q6QCL8J6FN"
        )
        #expect(fromSigning == "iCloud.org.pov-it.Q6QCL8J6FN.meals")
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Resolved team falls back to Q6QCL8J6FN")
    func resolvedTeamFallback() {
        #expect(AIInsights.MealCompanionShareSettings.resolvedTeamID(signingTeamID: "") == "Q6QCL8J6FN")
        #expect(AIInsights.MealCompanionShareSettings.resolvedTeamID(signingTeamID: "TEAMID") == "Q6QCL8J6FN")
        #expect(AIInsights.MealCompanionShareSettings.resolvedTeamID(signingTeamID: "Q6QCL8J6FN") == "Q6QCL8J6FN")
    }

    @Test("Invite URLs must be https iCloud share links")
    func inviteURLValidation() {
        let accept = [
            "https://www.icloud.com/share/ABC123",
            "https://share.icloud.com/share/xyz",
            "https://icloud.com/share/0a1b2c"
        ]
        for raw in accept {
            #expect(AIInsights.MealCompanionShareSettings.validatedICloudShareURL(from: raw) != nil)
        }

        let reject = [
            "",
            "   ",
            "not a url",
            "http://www.icloud.com/share/ABC",
            "https://example.com/share/ABC",
            "https://www.icloud.com/",
            "https://www.icloud.com",
            "file:///tmp/share",
            "cloudkit-share://abc",
            "https://evil-icloud.com.example/share/x"
        ]
        for raw in reject {
            #expect(AIInsights.MealCompanionShareSettings.validatedICloudShareURL(from: raw) == nil)
        }
    }

    @Test("Stored invite URL ignores invalid values and never invents a link")
    func storedShareURLIgnoresInvalidAndDoesNotInvent() {
        let suite = "MealGalleryShareTests.shareurl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)

        #expect(AIInsights.MealCompanionShareSettings.shareURLString(defaults) == nil)

        defaults.set("garbage", forKey: AIInsights.MealCompanionShareSettings.shareURLKey)
        #expect(AIInsights.MealCompanionShareSettings.shareURLString(defaults) == nil)

        AIInsights.MealCompanionShareSettings.persistShareURLString("https://example.com/nope", defaults: defaults)
        #expect(AIInsights.MealCompanionShareSettings.shareURLString(defaults) == nil)

        AIInsights.MealCompanionShareSettings.persistShareURL(nil, defaults: defaults)
        #expect(AIInsights.MealCompanionShareSettings.shareURLString(defaults) == nil)

        let real = "https://www.icloud.com/share/ExampleToken"
        AIInsights.MealCompanionShareSettings.persistShareURLString(real, defaults: defaults)
        #expect(AIInsights.MealCompanionShareSettings.shareURLString(defaults) == real)

        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Keyboard dock overlap is zero when the view is already above the keyboard")
    func keyboardDockNoDoublePadWhenAlreadyLifted() {
        let view = CGRect(x: 0, y: 0, width: 390, height: 508)
        let keyboard = CGRect(x: 0, y: 508, width: 390, height: 336)
        #expect(AIInsightsKeyboardDockMath.overlap(viewFrame: view, keyboardFrame: keyboard) == 0)
    }

    @Test("Keyboard dock overlap matches keyboard coverage on an unlifted view")
    func keyboardDockPadsUnliftedView() {
        let view = CGRect(x: 0, y: 0, width: 390, height: 844)
        let keyboard = CGRect(x: 0, y: 508, width: 390, height: 336)
        #expect(AIInsightsKeyboardDockMath.overlap(viewFrame: view, keyboardFrame: keyboard) == 336)
    }

    @Test("Keyboard dock overlap is zero when the keyboard is hidden")
    func keyboardDockHiddenKeyboard() {
        let view = CGRect(x: 0, y: 0, width: 390, height: 844)
        #expect(AIInsightsKeyboardDockMath.overlap(viewFrame: view, keyboardFrame: .zero) == 0)
        let offscreen = CGRect(x: 0, y: 844, width: 390, height: 336)
        #expect(AIInsightsKeyboardDockMath.overlap(viewFrame: view, keyboardFrame: offscreen) == 0)
    }

    @Test("Keyboard dock overlap stays stable after applying pad")
    func keyboardDockOverlapIgnoresOwnPad() {
        let keyboard = CGRect(x: 0, y: 508, width: 390, height: 336)
        let unpadded = CGRect(x: 0, y: 0, width: 390, height: 844)
        #expect(
            AIInsightsKeyboardDockMath.overlap(viewFrame: unpadded, keyboardFrame: keyboard, appliedPad: 0) == 336
        )
        let padded = CGRect(x: 0, y: 0, width: 390, height: 508)
        #expect(
            AIInsightsKeyboardDockMath.overlap(viewFrame: padded, keyboardFrame: keyboard, appliedPad: 336) == 336
        )
        #expect(
            AIInsightsKeyboardDockMath.overlap(viewFrame: .zero, keyboardFrame: keyboard, appliedPad: 0) == nil
        )
    }

    @Test("Composer lift subtracts only the resting home-indicator inset")
    func composerLiftAboveHomeIndicator() {
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 0, restingBottomInset: 34) == 0)
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 34, restingBottomInset: 34) == 0)
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 336, restingBottomInset: 34) == 302)
        // A keyboard-height safe area must not be what we subtract. Callers
        // pass the inset captured while the keyboard was hidden.
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 336, restingBottomInset: 0) == 336)
    }

    @Test("Window cover rejects a hidden keyboard and a bad first-show frame")
    func windowCoverHiddenAndImplausible() {
        #expect(AIInsightsKeyboardDockMath.windowCover(keyboardMinY: 844, keyboardHeight: 336, windowHeight: 844) == 0)
        #expect(AIInsightsKeyboardDockMath.windowCover(keyboardMinY: 508, keyboardHeight: 336, windowHeight: 844) == 336)
        #expect(AIInsightsKeyboardDockMath.windowCover(keyboardMinY: -200, keyboardHeight: 1200, windowHeight: 844) == 0)
        #expect(AIInsightsKeyboardDockMath.windowCover(keyboardMinY: 0, keyboardHeight: 0, windowHeight: 844) == 0)
    }

    @Test("Resting inset keeps the tab bar and ignores the keyboard")
    func restingInsetStaysPutWhileKeyboardIsUp() {
        let hidden = AIInsightsKeyboardDockMath.restingBottomInset(current: 0, candidate: 34, keyboardCover: 0)
        #expect(hidden == 34)
        // The window inset is only the home indicator. The host inset includes
        // the tab bar and must replace it, including after the keyboard is up.
        let tab = AIInsightsKeyboardDockMath.restingBottomInset(current: 34, candidate: 83, keyboardCover: 336)
        #expect(tab == 83)
        let notShrunk = AIInsightsKeyboardDockMath.restingBottomInset(current: 83, candidate: 34, keyboardCover: 0)
        #expect(notShrunk == 83)
        let showing = AIInsightsKeyboardDockMath.restingBottomInset(current: 83, candidate: 336, keyboardCover: 336)
        #expect(showing == 83)
        // A safe area animating toward the keyboard must not raise the inset.
        let growing = AIInsightsKeyboardDockMath.restingBottomInset(current: 83, candidate: 120, keyboardCover: 336)
        #expect(growing == 83)
    }

    @Test("Composer lift subtracts the tab bar the bar already sits on")
    func composerLiftSubtractsTabBar() {
        // Subtracting only the 34pt home indicator leaves a 49pt gap, the
        // part of an 83pt tab-bar inset above the home indicator.
        let windowOnly = AIInsightsKeyboardDockMath.composerLift(windowCover: 336, restingBottomInset: 34)
        let withTabBar = AIInsightsKeyboardDockMath.composerLift(windowCover: 336, restingBottomInset: 83)
        #expect(windowOnly - withTabBar == 49)
        #expect(withTabBar == 253)
        // A hidden guide must not lift a bar that already clears the tab bar.
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 34, restingBottomInset: 83) == 0)
        // A sheet has no tab bar; subtracting the home indicator still docks flush.
        #expect(AIInsightsKeyboardDockMath.composerLift(windowCover: 336, restingBottomInset: 34) == 302)
    }

    @Test("Saved meal thumbnails are center-cropped squares")
    @MainActor
    func mealThumbnailIsSquare() throws {
        let portrait = try #require(Self.jpeg(width: 90, height: 160))
        let portraitThumb = try #require(AIInsights.MealGalleryStore.makeThumbnailJPEG(from: portrait))
        let portraitImage = try #require(UIImage(data: portraitThumb))
        #expect(abs(portraitImage.size.width - portraitImage.size.height) < 1)
        #expect(abs(portraitImage.size.width - 90) < 1)

        let landscape = try #require(Self.jpeg(width: 200, height: 80))
        let landscapeThumb = try #require(AIInsights.MealGalleryStore.makeThumbnailJPEG(from: landscape))
        let landscapeImage = try #require(UIImage(data: landscapeThumb))
        #expect(abs(landscapeImage.size.width - landscapeImage.size.height) < 1)
        #expect(abs(landscapeImage.size.width - 80) < 1)

        let large = try #require(Self.jpeg(width: 800, height: 1400))
        let largeThumb = try #require(AIInsights.MealGalleryStore.makeThumbnailJPEG(from: large))
        let largeImage = try #require(UIImage(data: largeThumb))
        #expect(abs(largeImage.size.width - 320) < 1)
        #expect(abs(largeImage.size.height - 320) < 1)
    }

    @Test("Shared meal photos keep their aspect ratio and are capped at 2048 px")
    @MainActor
    func mealPhotoIsHD() throws {
        let large = try #require(Self.jpeg(width: 3000, height: 4000))
        let photo = try #require(AIInsights.MealGalleryStore.makePhotoJPEG(from: large))
        let image = try #require(UIImage(data: photo))
        #expect(abs(image.size.height - 2048) < 1)
        #expect(abs(image.size.width - 1536) < 1)

        let small = try #require(Self.jpeg(width: 800, height: 600))
        let keptPhoto = try #require(AIInsights.MealGalleryStore.makePhotoJPEG(from: small))
        let kept = try #require(UIImage(data: keptPhoto))
        #expect(abs(kept.size.width - 800) < 1)
        #expect(abs(kept.size.height - 600) < 1)
    }

    private static func jpeg(width: CGFloat, height: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.9)
    }

    @Test("Unentitled CloudKit container is refused")
    func unentitledContainerRefused() {
        #expect(
            AIInsights.MealCloudKitEntitlement.isContainerEntitled(
                "iCloud.org.pov-it.Q6QCL8J6FN.meals",
                signedIdentifiers: []
            ) == false
        )
        #expect(
            AIInsights.MealCloudKitEntitlement.isContainerEntitled(
                "iCloud.org.pov-it.OTHER.meals",
                signedIdentifiers: ["iCloud.org.pov-it.Q6QCL8J6FN.meals"]
            ) == false
        )
    }

    @Test("Provision plist lists the meals CloudKit container")
    func provisionPlistListsMealsContainer() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>com.apple.developer.icloud-container-identifiers</key>
                <array>
                    <string>iCloud.org.pov-it.Q6QCL8J6FN.meals</string>
                </array>
                <key>com.apple.developer.icloud-services</key>
                <array>
                    <string>CloudKit</string>
                </array>
            </dict>
        </dict>
        </plist>
        """
        let ids = AIInsights.MealCloudKitEntitlement.iCloudContainerIdentifiers(
            fromProvisioningProfile: Data(xml.utf8)
        )
        #expect(ids == ["iCloud.org.pov-it.Q6QCL8J6FN.meals"])
        #expect(
            AIInsights.MealCloudKitEntitlement.isContainerEntitled(
                "iCloud.org.pov-it.Q6QCL8J6FN.meals",
                signedIdentifiers: ids
            )
        )
    }

    @Test("Unreadable signing entitlements are not a false not-entitled")
    func unreadableSigningIsUnknownNotDenied() {
        let container = "iCloud.org.pov-it.Q6QCL8J6FN.meals"
        #expect(
            AIInsights.MealCloudKitEntitlement.check(container, source: .unreadable) == .unreadable
        )
        #expect(
            AIInsights.MealCloudKitEntitlement.check(
                container,
                source: .readable([])
            ) == .missing
        )
        #expect(
            AIInsights.MealCloudKitEntitlement.check(
                container,
                source: .readable([container])
            ) == .entitled
        )
        #expect(
            AIInsights.MealCloudKitEntitlement.isContainerEntitled(container, signedIdentifiers: []) == false
        )
        let unreadable = AIInsights.MealCompanionShareError.unreadableSigningEntitlements.localizedDescription
        #expect(unreadable.localizedCaseInsensitiveContains("signing entitlements"))
        #expect(!unreadable.localizedCaseInsensitiveContains("not entitled"))
    }

    @Test("Entitlements dict lists the meals CloudKit container")
    func entitlementsDictListsMealsContainer() {
        let ids = AIInsights.MealCloudKitEntitlement.iCloudContainerIdentifiers(
            fromEntitlements: [
                "com.apple.developer.icloud-container-identifiers": [
                    "iCloud.org.pov-it.Q6QCL8J6FN.meals"
                ]
            ]
        )
        #expect(ids == ["iCloud.org.pov-it.Q6QCL8J6FN.meals"])
    }

    @Test("Production schema missing MealFeed is worded for Dashboard deploy")
    func productionSchemaMissingMealFeedCopy() {
        let raw = "Error saving record <CKRecordID: 0x7d9534e680; recordName=MealFeedRoot, zoneID=MealsZone:__defaultOwner__> to server: Cannot create new type MealFeed in production schema"
        #expect(AIInsights.MealCompanionShareError.isProductionSchemaMissing(description: raw))
        let mapped = AIInsights.MealCompanionShareError.productionSchemaMissing.localizedDescription
        #expect(mapped.contains("CloudKit Production schema missing MealFeed"))
        #expect(mapped.contains("CloudKit Dashboard"))
        #expect(!mapped.contains("CKRecordID"))
        #expect(!mapped.contains("0x7d9534e680"))
        #expect(
            AIInsights.MealCompanionShareError.isProductionSchemaMissing(description: "network timeout") == false
        )
        let schemaError = NSError(domain: "CKErrorDomain", code: 15, userInfo: [
            NSLocalizedDescriptionKey: raw
        ])
        let fromError = AIInsights.MealCompanionShareError.fromCloudKit(schemaError).localizedDescription
        #expect(fromError.contains("CloudKit Dashboard"))
        #expect(!fromError.contains("No invite link yet"))
        #expect(!fromError.contains("0x7d9534e680"))
    }

    @Test("Create failure shows CKError code and short message, not the idle invite line")
    func inviteFailureSurfacesCloudKitCode() {
        let idle = AIInsights.MealCompanionShareError.shareURLMissing.localizedDescription
        #expect(idle.contains("No invite link yet"))

        let failed = AIInsights.MealCompanionShareError.inviteCreateFailed(
            "CloudKit saved MealFeedRoot but CKShare.url was empty."
        ).localizedDescription
        #expect(failed.hasPrefix("Invite create failed:"))
        #expect(failed.contains("CKShare.url was empty"))
        #expect(!failed.contains("No invite link yet"))

        let raw = "Error saving record <CKRecordID: 0x7d9534e680; recordName=MealFeedRoot, zoneID=MealsZone:__defaultOwner__> to server: Zone was busy"
        let busy = NSError(domain: "CKErrorDomain", code: 23, userInfo: [
            NSLocalizedDescriptionKey: raw
        ])
        let summary = AIInsights.MealCompanionShareError.diagnosticSummary(busy)
        #expect(summary.contains("CKError 23"))
        #expect(summary.contains("zoneBusy"))
        #expect(summary.contains("Zone was busy"))
        #expect(!summary.contains("0x7d9534e680"))
        #expect(!summary.contains("No invite link yet"))
        #expect(AIInsights.MealCompanionShareError.userFacingMessage(for: busy) == summary)

        let signedOut = NSError(domain: "CKErrorDomain", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "The operation couldn’t be completed. (CKErrorDomain error 9.)",
            NSLocalizedFailureReasonErrorKey: "Not signed in to iCloud"
        ])
        let auth = AIInsights.MealCompanionShareError.diagnosticSummary(signedOut)
        #expect(auth.contains("CKError 9"))
        #expect(auth.contains("notAuthenticated"))
        #expect(auth.contains("Not signed in to iCloud"))
        #expect(!auth.contains("couldn’t be completed"))

        let inner = NSError(domain: "CKErrorDomain", code: 15, userInfo: [
            NSLocalizedDescriptionKey: "Server rejected the share URL"
        ])
        let partial = NSError(domain: "CKErrorDomain", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "The operation couldn’t be completed. (CKErrorDomain error 2.)",
            "CKPartialErrors": ["MealFeedRoot": inner]
        ])
        let partialSummary = AIInsights.MealCompanionShareError.diagnosticSummary(partial)
        #expect(partialSummary.contains("CKError 2"))
        #expect(partialSummary.contains("partialFailure"))
        #expect(partialSummary.contains("CKError 15"))
        #expect(partialSummary.contains("serverRejectedRequest"))
        #expect(partialSummary.contains("Server rejected the share URL"))
        #expect(!partialSummary.contains("No invite link yet"))
    }

    @Test("Stuck share without a URL is replaced; a usable share is kept")
    func stuckShareRecoveryPlan() {
        #expect(AIInsights.MealShareInviteRecovery.plan(for: .noShare) == .createShare)
        #expect(AIInsights.MealShareInviteRecovery.plan(for: .usableURL) == .keepExistingShare)
        #expect(AIInsights.MealShareInviteRecovery.plan(for: .shareWithoutURL) == .replaceBrokenShare)
        #expect(AIInsights.MealShareInviteRecovery.plan(for: .danglingShareReference) == .replaceBrokenShare)
        #expect(
            AIInsights.MealShareInviteRecovery.linkState(
                hasShareReference: true,
                shareRecordMissing: false,
                validatedURL: nil
            ) == .shareWithoutURL
        )
        #expect(
            AIInsights.MealShareInviteRecovery.plan(
                for: AIInsights.MealShareInviteRecovery.linkState(
                    hasShareReference: true,
                    shareRecordMissing: false,
                    validatedURL: nil
                )
            ) == .replaceBrokenShare
        )
        #expect(
            AIInsights.MealShareInviteRecovery.linkState(
                hasShareReference: true,
                shareRecordMissing: false,
                validatedURL: ""
            ) == .shareWithoutURL
        )
        #expect(
            AIInsights.MealShareInviteRecovery.linkState(
                hasShareReference: true,
                shareRecordMissing: true,
                validatedURL: nil
            ) == .danglingShareReference
        )
        #expect(
            AIInsights.MealShareInviteRecovery.linkState(
                hasShareReference: true,
                shareRecordMissing: false,
                validatedURL: "https://www.icloud.com/share/Token"
            ) == .usableURL
        )
        #expect(
            AIInsights.MealShareInviteRecovery.linkState(
                hasShareReference: false,
                shareRecordMissing: false,
                validatedURL: nil
            ) == .noShare
        )

        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 30,
                description: "record is already shared"
            )
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 31,
                description: "share reference could not be found"
            )
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 15,
                description: "Cannot create new type MealFeed in production schema"
            ) == false
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 9,
                description: "Not signed in to iCloud"
            ) == false
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 4,
                description: "network failure"
            ) == false
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 2,
                partialCodes: [30],
                description: "partial failure"
            )
        )
        #expect(
            AIInsights.MealShareInviteRecovery.shouldReplaceShare(
                afterFailureCode: 2,
                partialCodes: [9],
                description: "partial failure"
            ) == false
        )

        let schemaInner = NSError(domain: "CKErrorDomain", code: 15, userInfo: [
            NSLocalizedDescriptionKey: "Cannot create new type MealFeed in production schema"
        ])
        let schemaPartial = NSError(domain: "CKErrorDomain", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "The operation couldn’t be completed. (CKErrorDomain error 2.)",
            "CKPartialErrors": ["MealFeedRoot": schemaInner]
        ])
        #expect(AIInsights.MealShareInviteRecovery.shouldReplaceShare(after: schemaPartial) == false)
        let dashboard = AIInsights.MealCompanionShareError.fromCloudKit(schemaPartial).localizedDescription
        #expect(dashboard.contains("CloudKit Dashboard"))
        #expect(!dashboard.contains("No invite link yet"))
    }

    @Test("Owner display name defaults to Trio, not the Meal placeholder")
    func ownerDisplayNameIsNotMealPlaceholder() {
        let suite = "MealGalleryShareTests.owner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        #expect(AIInsights.MealCompanionShareSettings.ownerDisplayName(defaults) == "Trio")
        #expect(
            AIInsights.MealCompanionShareSettings.ownerDisplayNameForSave(
                existingCloudValue: "Meal",
                defaults: defaults
            ) == "Trio"
        )
        #expect(
            AIInsights.MealCompanionShareSettings.ownerDisplayNameForSave(
                existingCloudValue: "Owner",
                defaults: defaults
            ) == "Owner"
        )
        AIInsights.MealCompanionShareSettings.setOwnerDisplayName("Alex", defaults: defaults)
        #expect(
            AIInsights.MealCompanionShareSettings.ownerDisplayNameForSave(
                existingCloudValue: "Meal",
                defaults: defaults
            ) == "Alex"
        )
        AIInsights.MealCompanionShareSettings.setOwnerDisplayName("  ", defaults: defaults)
        #expect(AIInsights.MealCompanionShareSettings.storedOwnerDisplayName(defaults).isEmpty)
        #expect(AIInsights.MealShareInviteRecovery.iCloudAccountStatusName(1) == "available")
        #expect(AIInsights.MealShareInviteRecovery.iCloudAccountStatusName(3) == "noAccount")
        #expect(AIInsights.MealShareInviteRecovery.plan(for: .noShare) == .createShare)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("gemini-flash-latest omits thinkingLevel MINIMAL")
    func geminiFlashLatestOmitsUnsupportedThinking() {
        #expect(
            AIInsights.AIServiceAdapter.geminiThinkingConfigWhenDisabling(model: "gemini-flash-latest") == nil
        )
        let gemini3 = AIInsights.AIServiceAdapter.geminiThinkingConfigWhenDisabling(model: "gemini-3.5-flash")
        #expect(gemini3?["thinkingLevel"] as? String == "minimal")
        let gemini25 = AIInsights.AIServiceAdapter.geminiThinkingConfigWhenDisabling(model: "gemini-2.5-flash")
        #expect(gemini25?["thinkingBudget"] as? Int == 0)
        let gemini38 = AIInsights.AIServiceAdapter.geminiThinkingConfigWhenDisabling(model: "gemini-3.8-flash")
        #expect(gemini38?["thinkingLevel"] as? String == "LOW")
        let neon = AIInsights.AIServiceAdapter.geminiThinkingConfigWhenDisabling(model: "gemini-4-neon")
        #expect(neon?["thinkingLevel"] as? String == "LOW")
        #expect(AIInsights.AIProvider.resolvedFoodFinderGeminiModel("") == "gemini-4-neon")
        #expect(AIInsights.AIProvider.resolvedFoodFinderGeminiModel("gemini-3.8-flash") == "gemini-4-neon")
        #expect(AIInsights.AIProvider.resolvedFoodFinderGeminiModel("gemini-2.5-flash") == "gemini-2.5-flash")
    }
}

// MARK: - FoodFinder → bolus calculator handoff

/// Runs the real calculator state through the app container, the way `Treatments.RootView` drives it.
/// The recommendation itself can be 0 here (no glucose or loop in the test store), so the check is the
/// calculation breakdown: `wholeCob` only includes the meal when a calculation ran with its carbs.
@Suite("FoodFinder meal handed to the bolus calculator", .serialized)
struct FoodFinderBolusHandoffTests {
    let resolver = TrioApp().resolver

    private func storeHandoff(carbs: Double) {
        AIInsights.FoodBolusHandoff.store(AIInsights.FoodBolusHandoff(
            carbs: carbs,
            fat: 0,
            protein: 0,
            note: "Test meal",
            createdAt: Date().addingTimeInterval(-90),
            useReducedBolus: false
        ))
    }

    /// What `configureView` does on the first appear.
    @MainActor private func present(_ state: Treatments.StateModel) {
        state.isActive = true
        state.resolver = resolver
    }

    @MainActor private func waitUntil(_ timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    @MainActor private func tearDown(_ state: Treatments.StateModel) {
        state.isActive = false
        state.cleanupTreatmentState()
        UserDefaults.standard.removeObject(forKey: AIInsights.FoodBolusHandoff.userDefaultsKey)
    }

    @Test("Opening the calculator with a meal calculates with its carbs, not as a backdated entry")
    @MainActor func handoffOnOpenCalculatesWithMealCarbs() async {
        storeHandoff(carbs: 42.4)
        let state = Treatments.StateModel()
        present(state)

        let calculated = await waitUntil { state.carbs == 42 && state.wholeCob > 0 }
        #expect(calculated)
        #expect(abs(state.date.timeIntervalSince(state.defaultDate)) <= 1)
        #expect(UserDefaults.standard.data(forKey: AIInsights.FoodBolusHandoff.userDefaultsKey) == nil)
        tearDown(state)
    }

    @Test("A calculator torn down by a covering screen comes back and calculates the meal")
    @MainActor func reactivatedCalculatorCalculatesMeal() async {
        storeHandoff(carbs: 30)
        let state = Treatments.StateModel()
        present(state)
        // What a full-screen cover used to do to the calculator underneath: `onDisappear` cleanup mid-setup.
        state.isActive = false
        state.cleanupTreatmentState()

        state.reactivateIfNeeded()

        let calculated = await waitUntil { state.isActive && state.carbs == 30 && state.wholeCob > 0 }
        #expect(calculated)
        tearDown(state)
    }

    @Test("A meal arriving after the calculator is set up (FoodFinder sheet dismissed) calculates")
    @MainActor func handoffAfterSetupCalculates() async {
        UserDefaults.standard.removeObject(forKey: AIInsights.FoodBolusHandoff.userDefaultsKey)
        let state = Treatments.StateModel()
        present(state)
        try? await Task.sleep(nanoseconds: 3_000_000_000)

        storeHandoff(carbs: 25)
        let applied = await state.applyFoodFinderHandoffIfNeeded()
        #expect(applied)
        #expect(state.carbs == 25)
        #expect(state.wholeCob > 0)
        tearDown(state)
    }
}


// MARK: - Start page with data from earlier builds

/// Hosts the real FoodFinder start-page library in a window and lets it load and lay out, with data in the shapes
/// earlier builds left on the phone. A crash in any of these is a crash on opening FoodFinder.
@Suite("FoodFinder start page with data from earlier builds", .serialized)
@MainActor
struct FoodFinderStartPageLegacyDataTests {
    private struct Host: View {
        let recent: [AIInsights.FoodAnalysisResult]
        let saved: [AIInsights.LibrarySavedMeal]
        @FocusState private var focus: Bool

        var body: some View {
            ScrollView {
                AIInsights.MealLibrarySection(fallbackResults: recent, savedMeals: saved, searchFocus: $focus)
            }
        }
    }

    private static let keys = [
        AIInsights.MealGalleryStore.indexKey,
        AIInsights.MealGalleryStore.indexKey + ".unreadable",
        AIInsights.MealGalleryStore.groupNamesKey,
        AIInsights.MealFolderStore.namesKey,
        AIInsights.MealFolderStore.assignmentsKey,
        AIInsights.MealFolderStore.migratedKey,
        AIInsights.SavedMealFolderStore.namesKey,
        AIInsights.SavedMealFolderStore.assignmentsKey,
        "ai_foodfinder_saved_meals_expanded",
        "ai_foodfinder_recent",
        "ai_foodfinder_frequent"
    ]

    private func withStoredValues(_ values: [String: Any], _ body: () -> Void) {
        let defaults = UserDefaults.standard
        let previous = Self.keys.map { ($0, defaults.object(forKey: $0)) }
        Self.keys.forEach { defaults.removeObject(forKey: $0) }
        values.forEach { defaults.set($0.value, forKey: $0.key) }
        body()
        for (key, value) in previous {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    private func render(recent: [AIInsights.FoodAnalysisResult] = [], saved: [AIInsights.LibrarySavedMeal] = []) {
        host(Host(recent: recent, saved: saved))
    }

    private func host<Content: View>(_ content: Content, cycles: Int = 25) {
        let controller = UIHostingController(rootView: content)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        }
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        for _ in 0 ..< cycles {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        window.isHidden = true
    }

    private func meal(_ name: String, id: UUID = UUID(), minutesAgo: Double = 30, portion: String = "1 plate")
        -> AIInsights.FoodAnalysisResult
    {
        AIInsights.FoodAnalysisResult(
            id: id,
            items: [AIInsights.FoodItem(name: name, portion: portion, carbs: 40, fat: 10, protein: 12, fiber: 2, calories: 300)],
            rawResponse: nil,
            timestamp: Date().addingTimeInterval(-minutesAgo * 60),
            source: .aiText,
            imageData: nil,
            mealDescription: name,
            mealName: name
        )
    }

    private func indexJSON(_ entries: [[String: Any]]) -> Data {
        (try? JSONSerialization.data(withJSONObject: entries)) ?? Data()
    }

    private func entry(id: UUID, name: String, secondsAgo: Double, extra: [String: Any] = [:]) -> [String: Any] {
        var entry: [String: Any] = [
            "id": id.uuidString,
            "date": Date().addingTimeInterval(-secondsAgo).timeIntervalSinceReferenceDate,
            "mealName": name,
            "totalCarbs": 45,
            "thumbnailFilename": "\(id.uuidString).jpg"
        ]
        extra.forEach { entry[$0.key] = $0.value }
        return entry
    }

    private static func photo(_ color: UIColor) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }
        return image.jpegData(compressionQuality: 0.8)
    }

    @Test("The whole FoodFinder screen opens with photographed, saved and repeated meals stored")
    func wholeScreenOpens() throws {
        let repeated = UUID()
        var recent = (0 ..< 12).map { index in
            var result = meal(index.isMultiple(of: 3) ? "Cola" : "Meal \(index)", minutesAgo: Double(index * 90),
                              portion: index.isMultiple(of: 3) ? "330 ml" : "1 plate")
            if index.isMultiple(of: 2) { result.imageData = Self.photo(index.isMultiple(of: 4) ? .red : .blue) }
            return result
        }
        recent.insert(meal("Pasta", id: repeated, minutesAgo: 5), at: 0)
        recent.insert(meal("Pasta pesto", id: repeated, minutesAgo: 5), at: 1)
        let frequent = [meal("Pasta", id: repeated), meal("Pasta pesto", id: repeated)] + recent.prefix(5)
        let recentData = try JSONEncoder().encode(recent)
        let frequentData = try JSONEncoder().encode(Array(frequent))
        withStoredValues([
            "ai_foodfinder_recent": recentData,
            "ai_foodfinder_frequent": frequentData,
            AIInsights.SavedMealFolderStore.assignmentsKey: ["pasta": "Work"],
            AIInsights.MealGalleryStore.groupNamesKey: ["Home"]
        ]) {
            let resolver = TrioApp().resolver
            host(
                NavigationStack {
                    AIInsights.FoodFinderView(resolver: resolver)
                }
                .environment(\.managedObjectContext, CoreDataStack.shared.persistentContainer.viewContext)
                .environment(AppState()),
                cycles: 60
            )
        }
    }

    @Test("Plain saved, gallery and recent meals render")
    func plainData() {
        let id = UUID()
        withStoredValues([AIInsights.MealGalleryStore.indexKey: indexJSON([entry(id: id, name: "Pasta", secondsAgo: 600)])]) {
            render(
                recent: [meal("Soup"), meal("Toast", minutesAgo: 90)],
                saved: [AIInsights.LibrarySavedMeal(id: "kept-a", result: meal("Pasta", id: id), isKept: true)]
            )
        }
    }

    @Test("A kept meal saved under two names (same meal id twice) renders")
    func savedMealTwice() {
        let id = UUID()
        withStoredValues([:]) {
            render(
                recent: [meal("Soup")],
                saved: [
                    AIInsights.LibrarySavedMeal(id: "kept-1", result: meal("Pasta", id: id), isKept: true),
                    AIInsights.LibrarySavedMeal(id: "kept-2", result: meal("Pasta pesto", id: id), isKept: true),
                    AIInsights.LibrarySavedMeal(id: "kept-3", result: meal("Rice"), isKept: true),
                    AIInsights.LibrarySavedMeal(id: "kept-4", result: meal("Salad"), isKept: true)
                ]
            )
        }
    }

    @Test("A gallery index holding the same meal twice renders")
    func galleryMealTwice() {
        let id = UUID()
        withStoredValues([
            AIInsights.MealGalleryStore.indexKey: indexJSON([
                entry(id: id, name: "Pasta", secondsAgo: 600),
                entry(id: id, name: "Pasta", secondsAgo: 600),
                entry(id: UUID(), name: "Rice", secondsAgo: 900)
            ])
        ]) {
            render(recent: [meal("Pasta", id: id, minutesAgo: 10)])
        }
    }

    @Test("A recent list holding the same meal twice renders")
    func recentMealTwice() {
        let id = UUID()
        withStoredValues([:]) {
            render(recent: [meal("Soup", id: id), meal("Soup", id: id), meal("Toast")])
        }
    }

    @Test("Gallery entries and folders in unknown or older shapes render and keep the readable meals")
    func unknownShapes() {
        let good = UUID()
        withStoredValues([
            AIInsights.MealGalleryStore.indexKey: indexJSON([
                entry(id: good, name: "Pasta", secondsAgo: 600, extra: [
                    "mealSlot": "brunch",
                    "tags": ["Work", "work", " "],
                    "items": [["name": "Juice", "portion": "250 ml", "carbs": 25, "fat": 0, "protein": 0, "fiber": 0,
                               "calories": 110, "portionMultiplier": 1, "basisUnit": "litre"]]
                ]),
                ["id": "not-a-uuid", "date": "yesterday"],
                entry(id: UUID(), name: "Rice", secondsAgo: 900, extra: ["totalCarbs": "lots", "newField": ["a": 1]])
            ]),
            AIInsights.MealFolderStore.assignmentsKey: ["pasta": "Work", "rice": ["Lunch", 3]],
            AIInsights.MealFolderStore.namesKey: ["Work", "Work", ""],
            AIInsights.SavedMealFolderStore.assignmentsKey: ["pasta": ["Old"]],
            AIInsights.MealGalleryStore.groupNamesKey: "Work"
        ]) {
            render(recent: [meal("Juice", portion: "0,5 l")])
            #expect(AIInsights.MealGalleryStore.shared.loadIndex().contains { $0.id == good })
        }
    }
}

@Suite("Stored FoodFinder data from other builds loads without losing readable meals")
struct FoodFinderStoredDataToleranceTests {
    private func suite() -> UserDefaults {
        let name = "foodfinder-tolerance-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("A list with an unreadable entry keeps the rest, one per id, and keeps the bytes aside")
    func lossyListKeepsReadableEntries() throws {
        let defaults = suite()
        let id = UUID()
        let json = """
        [
          {"id": "\(id.uuidString)", "date": 700000000, "mealName": "Pasta", "thumbnailFilename": "a.jpg",
           "mealSlot": "brunch", "tags": ["Work", 3], "totalCarbs": "45",
           "items": [{"name": "Juice", "portion": "250 ml", "carbs": 25, "basisUnit": "litre"}, 7]},
          {"id": "\(id.uuidString)", "date": 700000000, "thumbnailFilename": "a.jpg"},
          {"id": "nope"},
          "garbage"
        ]
        """
        let data = Data(json.utf8)
        defaults.set(data, forKey: "list")

        let items = try #require(AIInsights.LossyJSONList.load(AIInsights.MealGalleryStore.GalleryItem.self, forKey: "list", defaults: defaults))
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.mealName == "Pasta")
        #expect(item.totalCarbs == 45)
        #expect(item.tags == ["Work"])
        #expect(item.mealSlot == AIInsights.MealSlot.from(date: item.date))
        #expect(item.items.map(\.name) == ["Juice"])
        #expect(item.items.first?.basisUnit == nil)
        #expect(AIInsights.DrinkClassifier.isDrink(item.items))
        #expect(defaults.data(forKey: "list.unreadable") == data)
    }

    @Test("Data that is not a list at all is kept aside and reads as empty")
    func notAList() {
        let defaults = suite()
        defaults.set(Data("{\"meals\": 3}".utf8), forKey: "list")
        #expect(AIInsights.LossyJSONList.load(AIInsights.FoodAnalysisResult.self, forKey: "list", defaults: defaults) == nil)
        #expect(defaults.data(forKey: "list.unreadable") != nil)
    }

    @Test("Saved meals with an unknown source or unit still load")
    func foodItemUnknownEnums() throws {
        let defaults = suite()
        let json = """
        [{"id": "\(UUID().uuidString)", "timestamp": 700000000, "source": "aiCamera", "mealName": "Cola",
          "items": [{"name": "Cola", "portion": "330 ml", "carbs": 35, "source": "newSource", "basisUnit": "cup",
                     "sourceURL": 12}]}]
        """
        defaults.set(Data(json.utf8), forKey: "frequent")
        let meals = try #require(AIInsights.LossyJSONList.load(AIInsights.FoodAnalysisResult.self, forKey: "frequent", defaults: defaults))
        #expect(meals.count == 1)
        #expect(meals.first?.items.first?.basisUnit == .unknown)
        #expect(meals.first?.totalCarbs == 35)
    }

    @Test("Folders stored as one name, a list or mixed values all read")
    func folderShapes() {
        let defaults = suite()
        defaults.set(["pasta": "Work", "rice": ["Lunch", 3, ""], "soup": 4], forKey: AIInsights.MealFolderStore.assignmentsKey)
        defaults.set(["Work", 5, "Home"], forKey: AIInsights.MealFolderStore.namesKey)
        defaults.set(["toast": ["Breakfast"]], forKey: AIInsights.SavedMealFolderStore.assignmentsKey)
        let store = AIInsights.MealFolderStore(defaults: defaults)
        #expect(store.assignments() == ["pasta": ["Work"], "rice": ["Lunch"]])
        #expect(store.folderNames() == ["Home", "Lunch", "Work"])
        #expect(AIInsights.SavedMealFolderStore(defaults: defaults).assignments() == ["toast": "Breakfast"])

        store.migrateIfNeeded(galleryItems: [], galleryGroupNames: [])
        #expect(store.folders(forMemberKey: "toast") == ["Breakfast"])
        #expect(store.folderNames().contains("Breakfast"))
    }
}

@Suite("Whole-meal portion scaling")
struct MealPortionScalingTests {
    private func meal(override: AIInsights.MacroOverride? = nil) -> AIInsights.FoodAnalysisResult {
        AIInsights.FoodAnalysisResult(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            items: [
                AIInsights.FoodItem(
                    name: "Bread",
                    portion: "1 slice (30 g)",
                    carbs: 15,
                    fat: 1,
                    protein: 3,
                    fiber: 1,
                    calories: 80,
                    portionMultiplier: 2
                ),
                AIInsights.FoodItem(
                    name: "Cheese",
                    portion: "1 slice",
                    carbs: 1,
                    fat: 5,
                    protein: 4,
                    fiber: 0,
                    calories: 60
                )
            ],
            rawResponse: nil,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            source: .aiText,
            manualMacroOverride: override,
            carbEstimateLowerRatio: 0.8,
            carbEstimateUpperRatio: 1.2
        )
    }

    @Test("A larger portion scales every ingredient and the carb band")
    func scalesIngredientsAndBounds() {
        let result = meal()
        #expect(result.totalCarbs == 31)
        #expect(result.appliedMealPortionMultiplier == 1)

        let larger = result.scaledToMealPortion(2)
        #expect(larger.id == result.id)
        #expect(larger.mealPortionMultiplier == 2)
        #expect(abs(larger.items[0].portionMultiplier - 4) < 0.0001)
        #expect(abs(larger.items[1].portionMultiplier - 2) < 0.0001)
        #expect(abs(larger.totalCarbs - 62) < 0.0001)
        #expect(abs(larger.totalProtein - 20) < 0.0001)
        #expect(abs((larger.carbEstimateLowerBound ?? 0) - 49.6) < 0.0001)
        #expect(abs((larger.carbEstimateUpperBound ?? 0) - 74.4) < 0.0001)
        #expect(abs((larger.carbEstimateUncertaintyUnits ?? 0) - 2.48) < 0.0001)

        let restored = larger.scaledToMealPortion(1)
        #expect(restored.mealPortionMultiplier == nil)
        #expect(abs(restored.items[0].portionMultiplier - 2) < 0.0001)
        #expect(abs(restored.totalCarbs - 31) < 0.0001)
    }

    @Test("Steps land on the absolute portion, and the range is clamped")
    func stepsAndClamp() {
        let result = meal()
        let oneAndAQuarter = result.scaledToMealPortion(1 + AIInsights.FoodAnalysisResult.mealPortionStep)
        #expect(abs(oneAndAQuarter.appliedMealPortionMultiplier - 1.25) < 0.0001)
        #expect(abs(oneAndAQuarter.totalCarbs - 38.75) < 0.0001)

        let halfAgain = oneAndAQuarter.scaledToMealPortion(1.5)
        #expect(abs(halfAgain.appliedMealPortionMultiplier - 1.5) < 0.0001)
        #expect(abs(halfAgain.items[0].portionMultiplier - 3) < 0.0001)

        let tiny = result.scaledToMealPortion(0.01)
        #expect(tiny.mealPortionMultiplier == AIInsights.FoodAnalysisResult.mealPortionRange.lowerBound)
        let huge = result.scaledToMealPortion(99)
        #expect(huge.mealPortionMultiplier == AIInsights.FoodAnalysisResult.mealPortionRange.upperBound)

        let unchanged = result.scaledToMealPortion(1)
        #expect(unchanged.mealPortionMultiplier == nil)
        #expect(unchanged.items[0].portionMultiplier == 2)
        #expect(unchanged.carbEstimateLowerBound == nil)
    }

    @Test("An edited total scales with the portion and still wins over the ingredients")
    func scalesManualOverride() {
        let result = meal(override: AIInsights.MacroOverride(carbs: 40, fat: 8, protein: nil, fiber: nil, calories: nil))
        #expect(result.totalCarbs == 40)
        #expect(result.totalFat == 8)
        #expect(result.totalProtein == 10)

        let doubled = result.scaledToMealPortion(2)
        #expect(doubled.totalCarbs == 80)
        #expect(doubled.totalFat == 16)
        #expect(abs(doubled.totalProtein - 20) < 0.0001)
        #expect(abs((doubled.carbEstimateLowerBound ?? 0) - 64) < 0.0001)
    }
}
