import Foundation

enum BolusShortcutLimit: String, JSON, CaseIterable, Identifiable {
    var id: String { rawValue }
    case notAllowed
    case limitWithSafetyChecks

    var displayName: String {
        switch self {
        case .notAllowed:
            return String(localized: "Not allowed")
        case .limitWithSafetyChecks:
            return String(localized: "Limit with Safety Checks")
        }
    }
}

struct TrioSettings: JSON, Equatable, Encodable {
    /// Maximum number of meal-time reminder preset buttons offered in the bolus calculator.
    static let mealTimeReminderPresetLimit = 3

    /// Drops non-positive and duplicate entries, sorts, and caps to `mealTimeReminderPresetLimit`.
    static func normalizedMealTimeReminderPresets(_ presets: [Decimal]) -> [Decimal] {
        let normalized = Array(Set(presets.filter { $0 > 0 })).sorted()
        return Array(normalized.prefix(mealTimeReminderPresetLimit))
    }

    var units: GlucoseUnits = .mgdL
    var dosingMode: DosingMode = .open
    var isUploadEnabled: Bool = false
    var isDownloadEnabled: Bool = false
    var useLocalGlucoseSource: Bool = false
    var localGlucosePort: Int = 8080
    var debugOptions: Bool = false
    var cgm: CGMType = .none
    var cgmPluginIdentifier: String = ""
    var uploadGlucose: Bool = true
    var uploadCGMSensorStates: Bool = false
    var uploadMealResearch: Bool = false
    var useCalendar: Bool = false
    var displayCalendarIOBandCOB: Bool = false
    var displayCalendarEmojis: Bool = false
    var glucoseBadge: Bool = false
    var carbsRequiredThreshold: Decimal = 10
    var showCarbsRequiredBadge: Bool = true
    var useFPUconversion: Bool = false
    var individualAdjustmentFactor: Decimal = 0.5
    var minuteInterval: Decimal = 30
    var delay: Decimal = 60
    var useAppleHealth: Bool = false
    var smoothGlucose: Bool = false
    var eA1cDisplayUnit: EstimatedA1cDisplayUnit = .percent
    var high: Decimal = 180
    var low: Decimal = 70
    var glucoseColorScheme: GlucoseColorScheme = .dynamicColor
    var xGridLines: Bool = true
    var yGridLines: Bool = true
    var hideInsulinBadge: Bool = false
    var allowDilution: Bool = false
    var insulinConcentration: Decimal = 1
    var showCobIobChart: Bool = true
    var rulerMarks: Bool = true
    var bolusDisplayThreshold: BolusDisplayThreshold = .allUnits
    var forecastDisplayType: ForecastDisplayType = .cone
    var maxCarbs: Decimal = 250
    var maxFat: Decimal = 250
    var maxProtein: Decimal = 250
    var confirmBolusFaster: Bool = false
    var showForecastWatch: Bool = false
    var watchUsageMode: WatchUsageMode = .companion
    /// The watch’s own urgent low alarm sounds through Silent Mode.
    var useCriticalAlertsWatch: Bool = false
    var uploadWatchReadingsToNightscout: Bool = false
    /// The watch's battery in the Nightscout device status; off, as followers may see Nightscout.
    var watchBatteryToNightscout: Bool = false
    var watchComplicationCornerValue: WatchComplicationValue = WatchComplicationDefaults.cornerValue
    var watchComplicationSecondaryValue: WatchComplicationValue = WatchComplicationDefaults.secondaryValue
    var watchComplicationStaleMinutes: Int = WatchComplicationDefaults.staleMinutes
    var watchComplicationColorMode: WatchComplicationColorMode = WatchComplicationDefaults.colorMode
    var overrideFactor: Decimal = 0.8
    var fattyMeals: Bool = false
    var fattyMealFactor: Decimal = 0.7
    var sweetMeals: Bool = false
    var sweetMealFactor: Decimal = 1
    var mealTimeReminderEnabled: Bool = false
    var mealTimeReminderPresets: [Decimal] = [15, 30]
    var displayPresets: Bool = true
    var confirmBolus: Bool = false
    var enableQuickPickTreatments: Bool = false
    var useLiveActivity: Bool = false
    var lockScreenView: LockScreenView = .simple
    var smartStackView: LockScreenView = .simple
    var liveActivitySimpleFontSize: LiveActivityFontSize = .large
    var displayGlucoseForecasts: Bool = false
    var bolusShortcut: BolusShortcutLimit = .notAllowed
    var timeInRangeType: TimeInRangeType = .timeInTightRange
    var homeStatsPanelFace: HomeStatsPanelFace = .timeInRange
    var homeStatsPanelRange: HomeStatsPanelRange = .today
    var requireAdjustmentsConfirmation: Bool = false
    var aiProvider: AIInsights.AIProvider = .google
    var aiModel: String = AIInsights.AIProvider.google.defaultModel
    var aiBaseURL: String = AIInsights.AIProvider.google.defaultEndpoint
    var aiDictationEnabled: Bool = false
    var aiDictationUsesSeparateProvider: Bool = false
    var aiDictationProvider: AIInsights.AIProvider = .google
    var aiDictationModel: String = AIInsights.AIProvider.google.defaultDictationModel
    var aiDictationBaseURL: String = AIInsights.AIProvider.google.defaultEndpoint
    var aiSystemPrompt: String = AIInsights.defaultChatSystemPrompt
    var aiEnabled: Bool = false
    var aiAnalysisPeriodDays: Int = 7
    var aiPersonality: AIPersonality = .clinicalExpert
    var openFoodFactsBaseURL: String = AIInsights.defaultOpenFoodFactsBaseURL
    var foodFinderLookupMode: AIInsights.FoodFinderLookupMode = .verifiedAgent
    var foodFinderOpenFoodFactsEnabled: Bool = true
    var foodFinderUSDAEnabled: Bool = false
    /// Albert Heijn lookups. Only used when an Albert Heijn token is set.
    var foodFinderAHEnabled: Bool = true
    /// Web search for nutrition pages (supermarket sites and others).
    var foodFinderWebEnabled: Bool = true
    var foodFinderPreferredSource: AIInsights.FoodSourceID = .openFoodFacts
    var foodFinderDoseGuardEnabled: Bool = true
    var foodFinderDoseGuardSamples: Int = 2
    /// `.cloud` skips the on-device model. `.onDevice` skips Gemini. `.automatic` uses both when each is available.
    var foodFinderPhotoEngine: AIInsights.FoodFinderPhotoEnginePreference = .automatic
    /// FoodFinder Gemini model. Empty values, the flash alias, and the previous default are treated as `gemini-4-neon`.
    var foodFinderGeminiModel: String = AIInsights.AIProvider.geminiFoodFinderModel
    /// Inject reverse-geocoded venue/locality into AI chat prompt. Off by default; first use triggers iOS Location permission prompt.
    var aiLocationContextEnabled: Bool = false
    /// Read dietaryCaffeine from Apple Health and merge with manual caffeine entries.
    /// First enable triggers HealthKit read-authorization prompt.
    var aiHealthKitCaffeineEnabled: Bool = false
    /// Read numberOfAlcoholicBeverages from Apple Health and merge with manual entries.
    var aiHealthKitAlcoholEnabled: Bool = false

    /// Selected Garmin watchface (Trio or SwissAlpine)
    var garminWatchface: GarminWatchface = .trio
    var garminDatafield: GarminDatafield = .none

    /// Primary attribute choice for Garmin display (COB, ISF, or Sensitivity Ratio)
    var primaryAttributeChoice: GarminPrimaryAttributeChoice = .cob

    /// Secondary attribute choice for Garmin display (TBR or Eventual BG)
    var secondaryAttributeChoice: GarminSecondaryAttributeChoice = .tbr

    /// Controls whether watchface data transmission is enabled
    var isWatchfaceDataEnabled: Bool = false

    /// Computed property that groups all Garmin settings into a single struct
    var garminSettings: GarminWatchSettings {
        get {
            GarminWatchSettings(
                watchface: garminWatchface,
                datafield: garminDatafield,
                primaryAttributeChoice: primaryAttributeChoice,
                secondaryAttributeChoice: secondaryAttributeChoice,
                isWatchfaceDataEnabled: isWatchfaceDataEnabled
            )
        }
        set {
            garminWatchface = newValue.watchface
            garminDatafield = newValue.datafield
            primaryAttributeChoice = newValue.primaryAttributeChoice
            secondaryAttributeChoice = newValue.secondaryAttributeChoice
            isWatchfaceDataEnabled = newValue.isWatchfaceDataEnabled
        }
    }
}

/// Used to decode settings keys that no longer have a matching stored property (e.g. renamed keys kept for migration).
private struct LegacyCodingKey: CodingKey {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue _: Int) { nil }
}

/// The established pattern for migrating a renamed `TrioSettings` key: add the new property with its
/// default value, decode the new key first, and fall back to this for the old key's persisted value so
/// existing users keep their setting under the new name. Reuse this (rather than hand-rolling a legacy
/// container) for any future `TrioSettings` key rename.
private func decodeLegacyBool(from decoder: Decoder, legacyKey: String) -> Bool? {
    guard let legacyContainer = try? decoder.container(keyedBy: LegacyCodingKey.self) else { return nil }
    return try? legacyContainer.decode(Bool.self, forKey: LegacyCodingKey(stringValue: legacyKey))
}

extension TrioSettings: Decodable {
    /// Custom decoder to handle incomplete JSON and provide default values for missing fields
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var settings = TrioSettings()

        if let units = try? container.decode(GlucoseUnits.self, forKey: .units) {
            settings.units = units
        }

        if let dosingMode = try? container.decode(DosingMode.self, forKey: .dosingMode) {
            settings.dosingMode = dosingMode
        } else if let legacyClosedLoop = decodeLegacyBool(from: decoder, legacyKey: "closedLoop") {
            // Migrate the pre-enum "closedLoop" key so existing users keep looping as before.
            settings.dosingMode = legacyClosedLoop ? .closed : .open
        }

        if let isUploadEnabled = try? container.decode(Bool.self, forKey: .isUploadEnabled) {
            settings.isUploadEnabled = isUploadEnabled
        }

        if let isDownloadEnabled = try? container.decode(Bool.self, forKey: .isDownloadEnabled) {
            settings.isDownloadEnabled = isDownloadEnabled
        }

        if let useLocalGlucoseSource = try? container.decode(Bool.self, forKey: .useLocalGlucoseSource) {
            settings.useLocalGlucoseSource = useLocalGlucoseSource
        }

        if let localGlucosePort = try? container.decode(Int.self, forKey: .localGlucosePort) {
            settings.localGlucosePort = localGlucosePort
        }

        if let debugOptions = try? container.decode(Bool.self, forKey: .debugOptions) {
            settings.debugOptions = debugOptions
        }

        if let cgm = try? container.decode(CGMType.self, forKey: .cgm) {
            settings.cgm = cgm
        }

        if let cgmPluginIdentifier = try? container.decode(String.self, forKey: .cgmPluginIdentifier) {
            settings.cgmPluginIdentifier = DeviceCatalog.cgmIdentifier(forPersistedIdentifier: cgmPluginIdentifier)
        }

        if let uploadGlucose = try? container.decode(Bool.self, forKey: .uploadGlucose) {
            settings.uploadGlucose = uploadGlucose
        }

        if let uploadCGMSensorStates = try? container.decode(Bool.self, forKey: .uploadCGMSensorStates) {
            settings.uploadCGMSensorStates = uploadCGMSensorStates
        }

        if let uploadMealResearch = try? container.decode(Bool.self, forKey: .uploadMealResearch) {
            settings.uploadMealResearch = uploadMealResearch
        }

        if let useCalendar = try? container.decode(Bool.self, forKey: .useCalendar) {
            settings.useCalendar = useCalendar
        }

        if let displayCalendarIOBandCOB = try? container.decode(Bool.self, forKey: .displayCalendarIOBandCOB) {
            settings.displayCalendarIOBandCOB = displayCalendarIOBandCOB
        }

        if let displayCalendarEmojis = try? container.decode(Bool.self, forKey: .displayCalendarEmojis) {
            settings.displayCalendarEmojis = displayCalendarEmojis
        }

        if let useAppleHealth = try? container.decode(Bool.self, forKey: .useAppleHealth) {
            settings.useAppleHealth = useAppleHealth
        }

        if let glucoseBadge = try? container.decode(Bool.self, forKey: .glucoseBadge) {
            settings.glucoseBadge = glucoseBadge
        }

        if let useFPUconversion = try? container.decode(Bool.self, forKey: .useFPUconversion) {
            settings.useFPUconversion = useFPUconversion
        }

        if let individualAdjustmentFactor = try? container.decode(Decimal.self, forKey: .individualAdjustmentFactor) {
            settings.individualAdjustmentFactor = individualAdjustmentFactor
        }

        if let fattyMeals = try? container.decode(Bool.self, forKey: .fattyMeals) {
            settings.fattyMeals = fattyMeals
        }

        if let fattyMealFactor = try? container.decode(Decimal.self, forKey: .fattyMealFactor) {
            settings.fattyMealFactor = fattyMealFactor
        }

        if let sweetMeals = try? container.decode(Bool.self, forKey: .sweetMeals) {
            settings.sweetMeals = sweetMeals
        }

        if let sweetMealFactor = try? container.decode(Decimal.self, forKey: .sweetMealFactor) {
            settings.sweetMealFactor = sweetMealFactor
        }

        if let mealTimeReminderEnabled = try? container.decode(Bool.self, forKey: .mealTimeReminderEnabled) {
            settings.mealTimeReminderEnabled = mealTimeReminderEnabled
        }

        if let mealTimeReminderPresets = try? container.decode([Decimal].self, forKey: .mealTimeReminderPresets) {
            settings.mealTimeReminderPresets = TrioSettings.normalizedMealTimeReminderPresets(mealTimeReminderPresets)
        }

        if let overrideFactor = try? container.decode(Decimal.self, forKey: .overrideFactor) {
            settings.overrideFactor = overrideFactor
        }

        if let minuteInterval = try? container.decode(Decimal.self, forKey: .minuteInterval) {
            settings.minuteInterval = minuteInterval
        }

        if let delay = try? container.decode(Decimal.self, forKey: .delay) {
            settings.delay = delay
        }

        if let carbsRequiredThreshold = try? container.decode(Decimal.self, forKey: .carbsRequiredThreshold) {
            settings.carbsRequiredThreshold = carbsRequiredThreshold
        }

        if let showCarbsRequiredBadge = try? container.decode(Bool.self, forKey: .showCarbsRequiredBadge) {
            settings.showCarbsRequiredBadge = showCarbsRequiredBadge
        }

        if let smoothGlucose = try? container.decode(Bool.self, forKey: .smoothGlucose) {
            settings.smoothGlucose = smoothGlucose
        }

        if let low = try? container.decode(Decimal.self, forKey: .low) {
            settings.low = low
        }

        if let high = try? container.decode(Decimal.self, forKey: .high) {
            settings.high = high
        }

        if let glucoseColorScheme = try? container.decode(GlucoseColorScheme.self, forKey: .glucoseColorScheme) {
            settings.glucoseColorScheme = glucoseColorScheme
        }

        if let xGridLines = try? container.decode(Bool.self, forKey: .xGridLines) {
            settings.xGridLines = xGridLines
        }

        if let yGridLines = try? container.decode(Bool.self, forKey: .yGridLines) {
            settings.yGridLines = yGridLines
        }

        if let showCobIobChart = try? container.decode(Bool.self, forKey: .showCobIobChart) {
            settings.showCobIobChart = showCobIobChart
        }

        if let hideInsulinBadge = try? container.decode(Bool.self, forKey: .hideInsulinBadge) {
            settings.hideInsulinBadge = hideInsulinBadge
        }

        if let allowDilution = try? container.decode(Bool.self, forKey: .allowDilution) {
            settings.allowDilution = allowDilution
        }

        if let insulinConcentration = try? container.decode(Decimal.self, forKey: .insulinConcentration) {
            settings.insulinConcentration = insulinConcentration
        }

        if let rulerMarks = try? container.decode(Bool.self, forKey: .rulerMarks) {
            settings.rulerMarks = rulerMarks
        }

        if let bolusDisplayThreshold = try? container.decode(BolusDisplayThreshold.self, forKey: .bolusDisplayThreshold) {
            settings.bolusDisplayThreshold = bolusDisplayThreshold
        }

        if let forecastDisplayType = try? container.decode(ForecastDisplayType.self, forKey: .forecastDisplayType) {
            settings.forecastDisplayType = forecastDisplayType
        }

        if let eA1cDisplayUnit = try? container.decode(EstimatedA1cDisplayUnit.self, forKey: .eA1cDisplayUnit) {
            settings.eA1cDisplayUnit = eA1cDisplayUnit
        }

        if let maxCarbs = try? container.decode(Decimal.self, forKey: .maxCarbs) {
            settings.maxCarbs = maxCarbs
        }

        if let maxFat = try? container.decode(Decimal.self, forKey: .maxFat) {
            settings.maxFat = maxFat
        }

        if let maxProtein = try? container.decode(Decimal.self, forKey: .maxProtein) {
            settings.maxProtein = maxProtein
        }

        if let confirmBolusFaster = try? container.decode(Bool.self, forKey: .confirmBolusFaster) {
            settings.confirmBolusFaster = confirmBolusFaster
        }

        if let showForecastWatch = try? container.decode(Bool.self, forKey: .showForecastWatch) {
            settings.showForecastWatch = showForecastWatch
        }

        if let watchUsageMode = try? container.decode(WatchUsageMode.self, forKey: .watchUsageMode) {
            settings.watchUsageMode = watchUsageMode
        }

        if let useCriticalAlertsWatch = try? container.decode(Bool.self, forKey: .useCriticalAlertsWatch) {
            settings.useCriticalAlertsWatch = useCriticalAlertsWatch
        }

        if let value = try? container.decode(Bool.self, forKey: .uploadWatchReadingsToNightscout) {
            settings.uploadWatchReadingsToNightscout = value
        }

        if let watchBatteryToNightscout = try? container.decode(Bool.self, forKey: .watchBatteryToNightscout) {
            settings.watchBatteryToNightscout = watchBatteryToNightscout
        }

        if let value = try? container.decode(WatchComplicationValue.self, forKey: .watchComplicationCornerValue) {
            settings.watchComplicationCornerValue = value
        }

        if let value = try? container.decode(WatchComplicationValue.self, forKey: .watchComplicationSecondaryValue) {
            settings.watchComplicationSecondaryValue = value
        }

        if let value = try? container.decode(Int.self, forKey: .watchComplicationStaleMinutes) {
            settings.watchComplicationStaleMinutes = WatchComplicationDefaults.clampedStaleMinutes(value)
        }

        if let value = try? container.decode(WatchComplicationColorMode.self, forKey: .watchComplicationColorMode) {
            settings.watchComplicationColorMode = value
        }

        if let displayPresets = try? container.decode(Bool.self, forKey: .displayPresets) {
            settings.displayPresets = displayPresets
        }

        if let confirmBolus = try? container.decode(Bool.self, forKey: .confirmBolus) {
            settings.confirmBolus = confirmBolus
        }

        if let enableQuickPickTreatments = try? container.decode(Bool.self, forKey: .enableQuickPickTreatments) {
            settings.enableQuickPickTreatments = enableQuickPickTreatments
        } else if let legacyValue = decodeLegacyBool(from: decoder, legacyKey: "enableQuickBolus") {
            // Migrate the pre-rename "enableQuickBolus" key so existing users keep their opt-in.
            settings.enableQuickPickTreatments = legacyValue
        }

        if let useLiveActivity = try? container.decode(Bool.self, forKey: .useLiveActivity) {
            settings.useLiveActivity = useLiveActivity
        }

        if let lockScreenView = try? container.decode(LockScreenView.self, forKey: .lockScreenView) {
            settings.lockScreenView = lockScreenView
        }

        if let smartStackView = try? container.decode(LockScreenView.self, forKey: .smartStackView) {
            settings.smartStackView = smartStackView
        }

        if let liveActivitySimpleFontSize = try? container
            .decode(LiveActivityFontSize.self, forKey: .liveActivitySimpleFontSize)
        {
            settings.liveActivitySimpleFontSize = liveActivitySimpleFontSize
        }

        if let displayGlucoseForecasts = try? container.decode(Bool.self, forKey: .displayGlucoseForecasts) {
            settings.displayGlucoseForecasts = displayGlucoseForecasts
        }

        if let bolusShortcut = try? container.decode(BolusShortcutLimit.self, forKey: .bolusShortcut) {
            settings.bolusShortcut = bolusShortcut
        }

        if let timeInRangeType = try? container.decode(TimeInRangeType.self, forKey: .timeInRangeType) {
            settings.timeInRangeType = timeInRangeType
        }

        if let homeStatsPanelFace = try? container.decode(HomeStatsPanelFace.self, forKey: .homeStatsPanelFace) {
            settings.homeStatsPanelFace = homeStatsPanelFace
        }

        if let homeStatsPanelRange = try? container.decode(HomeStatsPanelRange.self, forKey: .homeStatsPanelRange) {
            settings.homeStatsPanelRange = homeStatsPanelRange
        }

        if let requireAdjustmentsConfirmation = try? container.decode(Bool.self, forKey: .requireAdjustmentsConfirmation) {
            settings.requireAdjustmentsConfirmation = requireAdjustmentsConfirmation
        }

        if let garminWatchface = try? container.decode(GarminWatchface.self, forKey: .garminWatchface) {
            settings.garminWatchface = garminWatchface
        }

        if let garminDatafield = try? container.decode(GarminDatafield.self, forKey: .garminDatafield) {
            settings.garminDatafield = garminDatafield
        }

        if let primaryAttributeChoice = try? container
            .decode(GarminPrimaryAttributeChoice.self, forKey: .primaryAttributeChoice)
        {
            settings.primaryAttributeChoice = primaryAttributeChoice
        }

        if let secondaryAttributeChoice = try? container.decode(
            GarminSecondaryAttributeChoice.self,
            forKey: .secondaryAttributeChoice
        ) {
            settings.secondaryAttributeChoice = secondaryAttributeChoice
        }

        if let isWatchfaceDataEnabled = try? container.decode(Bool.self, forKey: .isWatchfaceDataEnabled) {
            settings.isWatchfaceDataEnabled = isWatchfaceDataEnabled
        }

        if let aiProvider = try? container.decode(AIInsights.AIProvider.self, forKey: .aiProvider) {
            settings.aiProvider = aiProvider
        }

        if let aiModel = try? container.decode(String.self, forKey: .aiModel) {
            settings.aiModel = aiModel
        }

        if let aiBaseURL = try? container.decode(String.self, forKey: .aiBaseURL) {
            settings.aiBaseURL = aiBaseURL
        }

        if let aiDictationEnabled = try? container.decode(Bool.self, forKey: .aiDictationEnabled) {
            settings.aiDictationEnabled = aiDictationEnabled
        }

        if let aiDictationUsesSeparateProvider = try? container.decode(
            Bool.self,
            forKey: .aiDictationUsesSeparateProvider
        ) {
            settings.aiDictationUsesSeparateProvider = aiDictationUsesSeparateProvider
        }

        if let aiDictationProvider = try? container.decode(AIInsights.AIProvider.self, forKey: .aiDictationProvider) {
            settings.aiDictationProvider = aiDictationProvider
        }

        if let aiDictationModel = try? container.decode(String.self, forKey: .aiDictationModel) {
            settings.aiDictationModel = aiDictationModel
        }

        if let aiDictationBaseURL = try? container.decode(String.self, forKey: .aiDictationBaseURL) {
            settings.aiDictationBaseURL = aiDictationBaseURL
        }

        if let aiSystemPrompt = try? container.decode(String.self, forKey: .aiSystemPrompt) {
            settings.aiSystemPrompt = aiSystemPrompt
        }

        if let aiEnabled = try? container.decode(Bool.self, forKey: .aiEnabled) {
            settings.aiEnabled = aiEnabled
        }

        if let aiAnalysisPeriodDays = try? container.decode(Int.self, forKey: .aiAnalysisPeriodDays) {
            settings.aiAnalysisPeriodDays = aiAnalysisPeriodDays
        }

        if let aiPersonality = try? container.decode(AIPersonality.self, forKey: .aiPersonality) {
            settings.aiPersonality = aiPersonality
        }

        if let openFoodFactsBaseURL = try? container.decode(String.self, forKey: .openFoodFactsBaseURL) {
            settings.openFoodFactsBaseURL = openFoodFactsBaseURL
        }

        if let foodFinderLookupMode = try? container.decode(
            AIInsights.FoodFinderLookupMode.self,
            forKey: .foodFinderLookupMode
        ) {
            settings.foodFinderLookupMode = foodFinderLookupMode
        }

        if let foodFinderOpenFoodFactsEnabled = try? container.decode(
            Bool.self,
            forKey: .foodFinderOpenFoodFactsEnabled
        ) {
            settings.foodFinderOpenFoodFactsEnabled = foodFinderOpenFoodFactsEnabled
        }

        if let foodFinderUSDAEnabled = try? container.decode(Bool.self, forKey: .foodFinderUSDAEnabled) {
            settings.foodFinderUSDAEnabled = foodFinderUSDAEnabled
        }

        if let foodFinderAHEnabled = try? container.decode(Bool.self, forKey: .foodFinderAHEnabled) {
            settings.foodFinderAHEnabled = foodFinderAHEnabled
        }

        if let foodFinderWebEnabled = try? container.decode(Bool.self, forKey: .foodFinderWebEnabled) {
            settings.foodFinderWebEnabled = foodFinderWebEnabled
        }

        if let foodFinderPreferredSource = try? container.decode(
            AIInsights.FoodSourceID.self,
            forKey: .foodFinderPreferredSource
        ) {
            settings.foodFinderPreferredSource = foodFinderPreferredSource
        }

        if let foodFinderDoseGuardEnabled = try? container.decode(
            Bool.self,
            forKey: .foodFinderDoseGuardEnabled
        ) {
            settings.foodFinderDoseGuardEnabled = foodFinderDoseGuardEnabled
        }

        if let foodFinderDoseGuardSamples = try? container.decode(
            Int.self,
            forKey: .foodFinderDoseGuardSamples
        ) {
            settings.foodFinderDoseGuardSamples = min(3, max(1, foodFinderDoseGuardSamples))
        }

        if let foodFinderPhotoEngine = try? container.decode(
            AIInsights.FoodFinderPhotoEnginePreference.self,
            forKey: .foodFinderPhotoEngine
        ) {
            settings.foodFinderPhotoEngine = foodFinderPhotoEngine
        }

        if let foodFinderGeminiModel = try? container.decode(String.self, forKey: .foodFinderGeminiModel) {
            let trimmed = foodFinderGeminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                settings.foodFinderGeminiModel = AIInsights.AIProvider.resolvedFoodFinderGeminiModel(trimmed)
            }
        }

        if let aiLocationContextEnabled = try? container.decode(Bool.self, forKey: .aiLocationContextEnabled) {
            settings.aiLocationContextEnabled = aiLocationContextEnabled
        }

        if let aiHealthKitCaffeineEnabled = try? container.decode(Bool.self, forKey: .aiHealthKitCaffeineEnabled) {
            settings.aiHealthKitCaffeineEnabled = aiHealthKitCaffeineEnabled
        }

        if let aiHealthKitAlcoholEnabled = try? container.decode(Bool.self, forKey: .aiHealthKitAlcoholEnabled) {
            settings.aiHealthKitAlcoholEnabled = aiHealthKitAlcoholEnabled
        }

        self = settings
    }
}

// MARK: - AI Personality

enum AIPersonality: String, CaseIterable, Identifiable, Codable, JSON {
    case clinicalExpert = "Clinical Expert"
    case supportiveCoach = "Supportive Coach"
    case dryWit = "Dry Wit"
    case toughLove = "Tough Love"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .clinicalExpert: return String(localized: "Clinical Expert", comment: "AI personality style")
        case .supportiveCoach: return String(localized: "Supportive Coach", comment: "AI personality style")
        case .dryWit: return String(localized: "Dry Wit", comment: "AI personality style")
        case .toughLove: return String(localized: "Tough Love", comment: "AI personality style")
        }
    }

    var systemPromptSuffix: String {
        switch self {
        case .clinicalExpert: return "Use precise medical terminology. Be concise and evidence-based."
        case .supportiveCoach: return "Be warm and encouraging. Acknowledge the effort of managing diabetes. Use supportive language."
        case .dryWit: return "Use dry humor where appropriate. Keep it factual but not boring. A light touch helps with tough topics."
        case .toughLove: return "Be direct and honest. If settings are clearly off, say so plainly. No sugar-coating."
        }
    }
}
