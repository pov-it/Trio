import Foundation
import Testing

@testable import Trio

@Suite("Trio Alerts: GlucoseAlertsStore seed + backfill", .serialized) struct GlucoseAlertsStoreTests {
    private static func makeStore(
        seed: [GlucoseAlert]? = nil,
        config: GlucoseAlertConfiguration? = nil
    ) -> GlucoseAlertsStore {
        let suiteName = "GlucoseAlertsStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let alertsKey = "alerts.\(suiteName)"
        let configKey = "config.\(suiteName)"
        if let seed {
            let data = try? JSONEncoder().encode(seed)
            defaults.set(data, forKey: alertsKey)
        }
        if let config {
            let data = try? JSONEncoder().encode(config)
            defaults.set(data, forKey: configKey)
        }
        return GlucoseAlertsStore(defaults: defaults, alertsKey: alertsKey, configKey: configKey)
    }

    @Test("Fresh store seeds one alert per type") func freshSeedAllTypes() {
        let store = Self.makeStore()
        let types = Set(store.alerts.map(\.type))
        for type in GlucoseAlertType.allCases {
            #expect(types.contains(type), "Missing seed for \(type)")
        }
        #expect(store.alerts.count == GlucoseAlertType.allCases.count)
    }

    @Test("Fresh store seeds the rate alarms disabled, everything else enabled") func freshSeedRateAlarmsDisabled() {
        let store = Self.makeStore()
        for alert in store.alerts {
            #expect(alert.isEnabled == !alert.type.isRateDriven, "Unexpected isEnabled for \(alert.type)")
        }
    }

    @Test("Backfilled rate alarms are disabled at 10 mg/dL per 5 min, limit 140 mg/dL") func backfillRateAlarmsDisabled() {
        let store = Self.makeStore(seed: [GlucoseAlert(type: .low)])
        for type in [GlucoseAlertType.fallingFast, .risingFast] {
            let alert = store.alerts.first { $0.type == type }
            #expect(alert?.isEnabled == false)
            #expect(alert?.thresholdMgDL == 10)
            #expect(alert?.glucoseLimitMgDL == 140)
        }
    }

    @Test("mmol/L moves disabled default rate alarms to 0.5 and 8.0 mmol/L and back") func unitDefaultsForRateAlarms() {
        let store = Self.makeStore()
        store.applyUnitDefaults(.mmolL)
        for alert in store.alerts where alert.type.isRateDriven {
            #expect(alert.thresholdMgDL == 9)
            #expect(alert.glucoseLimitMgDL == 144)
        }
        store.applyUnitDefaults(.mgdL)
        for alert in store.alerts where alert.type.isRateDriven {
            #expect(alert.thresholdMgDL == 10)
            #expect(alert.glucoseLimitMgDL == 140)
        }
    }

    @Test("Unit defaults leave enabled or customised rate alarms alone") func unitDefaultsKeepUserChoices() {
        var enabled = GlucoseAlert(type: .fallingFast)
        enabled.isEnabled = true
        var custom = GlucoseAlert(type: .risingFast)
        custom.isEnabled = false
        custom.thresholdMgDL = 15
        let store = Self.makeStore(seed: [enabled, custom])
        store.applyUnitDefaults(.mmolL)
        #expect(store.alerts.first { $0.id == enabled.id }?.thresholdMgDL == 10)
        #expect(store.alerts.first { $0.id == custom.id }?.thresholdMgDL == 15)
    }

    @Test("Legacy load (no carbsRequired) backfills the new type") func legacyLoadBackfillsCarbsRequired() {
        let legacy: [GlucoseAlert] = [
            GlucoseAlert(type: .urgentLow),
            GlucoseAlert(type: .low),
            GlucoseAlert(type: .forecastedLow),
            GlucoseAlert(type: .high)
        ]
        let store = Self.makeStore(seed: legacy)
        let types = Set(store.alerts.map(\.type))
        #expect(types.contains(.carbsRequired))
        #expect(store.alerts.count == GlucoseAlertType.allCases.count)
    }

    @Test("Backfill preserves user customizations on existing entries") func backfillPreservesCustomizations() {
        var custom = GlucoseAlert(type: .low)
        custom.thresholdMgDL = 65
        custom.soundFilename = "custom_sound.caf"
        custom.isEnabled = false
        let store = Self.makeStore(seed: [custom])
        let restored = store.alerts.first { $0.type == .low }!
        #expect(restored.thresholdMgDL == 65)
        #expect(restored.soundFilename == "custom_sound.caf")
        #expect(restored.isEnabled == false)
        // And new types still got appended.
        #expect(store.alerts.contains { $0.type == .carbsRequired })
    }

    @Test("Full load doesn't double up on existing types") func fullLoadNoDuplicates() {
        let full = GlucoseAlertType.allCases.map { GlucoseAlert(type: $0) }
        let store = Self.makeStore(seed: full)
        let countsByType = Dictionary(grouping: store.alerts, by: \.type).mapValues(\.count)
        for type in GlucoseAlertType.allCases {
            #expect(countsByType[type] == 1, "Duplicated \(type) on load")
        }
    }

    // MARK: - availableActiveOptions for new alarms

    private static func storeWithOnly(_ alerts: [GlucoseAlert]) -> GlucoseAlertsStore {
        let store = Self.makeStore()
        store.alerts = alerts
        return store
    }

    @Test("Single .always covers everything: no options available") func alwaysCoversAll() {
        let existing = GlucoseAlert(type: .low) // default .always
        let store = Self.storeWithOnly([existing])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .low).isEmpty)
    }

    @Test("Only .day taken → only .night available") func dayTakenOffersNight() {
        var existing = GlucoseAlert(type: .low)
        existing.activeOption = .day
        let store = Self.storeWithOnly([existing])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .low) == [.night])
    }

    @Test("Only .night taken → only .day available") func nightTakenOffersDay() {
        var existing = GlucoseAlert(type: .high)
        existing.activeOption = .night
        let store = Self.storeWithOnly([existing])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .high) == [.day])
    }

    @Test(".day + .night both taken → none available") func dayAndNightTakenLocked() {
        var day = GlucoseAlert(type: .forecastedLow)
        day.activeOption = .day
        var night = GlucoseAlert(type: .forecastedLow)
        night.activeOption = .night
        let store = Self.storeWithOnly([day, night])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .forecastedLow).isEmpty)
    }

    @Test("No alarm of this type → all three options available") func emptyOffersAll() {
        let store = Self.storeWithOnly([])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .carbsRequired) == [.always, .day, .night])
    }

    @Test("Gating is per-type — other types don't block") func gatingIsPerType() {
        let lowAlways = GlucoseAlert(type: .low) // .always blocks Low
        let store = Self.storeWithOnly([lowAlways])
        #expect(store.availableActiveOptions(forNewAlarmOfType: .low).isEmpty)
        #expect(store.availableActiveOptions(forNewAlarmOfType: .high) == [.always, .day, .night])
    }

    @Test("Editing an existing .day alarm: .always becomes pickable again") func editingExcludesSelf() {
        var existing = GlucoseAlert(type: .urgentLow)
        existing.activeOption = .day
        let store = Self.storeWithOnly([existing])
        let available = store.availableActiveOptions(forType: .urgentLow, excludingAlertID: existing.id)
        #expect(available == [.always, .day, .night])
    }

    @Test("Editing one of two split alarms: only own window available") func editingOneOfTwoSplit() {
        var day = GlucoseAlert(type: .low)
        day.activeOption = .day
        var night = GlucoseAlert(type: .low)
        night.activeOption = .night
        let store = Self.storeWithOnly([day, night])
        // Editing the .day alarm: .night is taken by the other, .always would conflict with .night.
        let editingDay = store.availableActiveOptions(forType: .low, excludingAlertID: day.id)
        #expect(editingDay == [.day])
    }

    /// Pins the user-reported regression: fresh install seeds every type with
    /// `.always`, so the Add picker must show every type as unavailable.
    @Test("Fresh-seeded store has no available windows for any type") func freshSeedHasNoneAvailable() {
        let store = Self.makeStore()
        for type in GlucoseAlertType.allCases {
            #expect(
                store.availableActiveOptions(forNewAlarmOfType: type).isEmpty,
                "Expected \(type) to be fully covered by the default .always seed"
            )
        }
    }

    @Test("One-time migration turns persisted low/urgentLow Silence override back on")
    func migratesPersistedLowFamilyOverrideOn() {
        var low = GlucoseAlert(type: .low)
        low.overridesSilenceAndDND = false
        var urgent = GlucoseAlert(type: .urgentLow)
        urgent.overridesSilenceAndDND = false
        var high = GlucoseAlert(type: .high)
        high.overridesSilenceAndDND = false
        let store = Self.makeStore(seed: [low, urgent, high])
        #expect(store.alerts.first { $0.type == .low }?.overridesSilenceAndDND == true)
        #expect(store.alerts.first { $0.type == .urgentLow }?.overridesSilenceAndDND == true)
        #expect(store.alerts.first { $0.type == .high }?.overridesSilenceAndDND == false)
    }

    @Test("One-time migration turns Trio-owned glucose alerts back on")
    func migratesTrioOwnsGlucoseAlertsOn() {
        var config = GlucoseAlertConfiguration()
        config.forceTrioAlertsWhenCGMProvidesOwn = false
        let store = Self.makeStore(config: config)
        #expect(store.configuration.forceTrioAlertsWhenCGMProvidesOwn == true)
    }

    @Test("One-time migration moves bundled low/urgentLow/high tones to system default")
    func migratesBundledTonesToSystemDefault() {
        var low = GlucoseAlert(type: .low)
        low.soundFilename = "trill.caf"
        var urgent = GlucoseAlert(type: .urgentLow)
        urgent.soundFilename = "urgent_low.caf"
        var high = GlucoseAlert(type: .high)
        high.soundFilename = "chime.caf"
        high.playsSound = false
        var forecast = GlucoseAlert(type: .forecastedLow)
        forecast.soundFilename = "bloom.caf"
        var carbs = GlucoseAlert(type: .carbsRequired)
        carbs.soundFilename = "bloop.caf"
        let store = Self.makeStore(seed: [low, urgent, high, forecast, carbs])

        #expect(store.alerts.first { $0.type == .low }?.soundFilename == AlarmSoundCatalog.systemDefault)
        #expect(store.alerts.first { $0.type == .urgentLow }?.soundFilename == AlarmSoundCatalog.systemDefault)
        #expect(store.alerts.first { $0.type == .high }?.soundFilename == AlarmSoundCatalog.systemDefault)
        #expect(store.alerts.first { $0.type == .high }?.playsSound == false)
        #expect(store.alerts.first { $0.type == .forecastedLow }?.soundFilename == "bloom.caf")
        #expect(store.alerts.first { $0.type == .carbsRequired }?.soundFilename == "bloop.caf")
        #expect(store.alerts.first { $0.type == .low }?.overridesSilenceAndDND == true)
        #expect(store.alerts.first { $0.type == .urgentLow }?.overridesSilenceAndDND == true)
    }

    @Test("System default tone migration runs once, so a later bundled pick sticks")
    func systemDefaultToneMigrationRunsOnce() {
        let suiteName = "GlucoseAlertsStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        var low = GlucoseAlert(type: .low)
        low.soundFilename = "trill.caf"
        defaults.set(try? JSONEncoder().encode([low]), forKey: "alerts")

        let first = GlucoseAlertsStore(defaults: defaults, alertsKey: "alerts", configKey: "config")
        #expect(first.alerts.first { $0.type == .low }?.soundFilename == AlarmSoundCatalog.systemDefault)
        #expect(defaults.bool(forKey: GlucoseAlertsStore.systemDefaultToneMigrationKey))

        var picked = first.alerts
        let index = picked.firstIndex { $0.type == .low }!
        picked[index].soundFilename = "trill.caf"
        defaults.set(try? JSONEncoder().encode(picked), forKey: "alerts")

        let second = GlucoseAlertsStore(defaults: defaults, alertsKey: "alerts", configKey: "config")
        #expect(second.alerts.first { $0.type == .low }?.soundFilename == "trill.caf")
    }

    @Test("Fresh configuration defaults to Trio-owned glucose alerts")
    func freshConfigTrioOwnsAlerts() {
        let store = Self.makeStore()
        #expect(store.configuration.forceTrioAlertsWhenCGMProvidesOwn == true)
    }
}
