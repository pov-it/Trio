import Foundation

enum AIInsights {
    static let defaultOpenFoodFactsBaseURL = "https://world.openfoodfacts.org/api/v2"

    enum FoodFinderLookupMode: String, CaseIterable, Identifiable, Codable, JSON {
        case aiEstimateOnly
        case verifiedAgent

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .aiEstimateOnly:
                return String(localized: "AI estimate only", comment: "FoodFinder lookup mode")
            case .verifiedAgent:
                return String(localized: "Verified lookup agent", comment: "FoodFinder lookup mode")
            }
        }
    }

    enum FoodSourceID: String, CaseIterable, Identifiable, Codable, JSON, Sendable {
        case aiEstimate
        case openFoodFacts
        case usda
        case ah
        /// A page found by web search. The badge shows the site, not a downloaded icon.
        case web

        var id: String { rawValue }

        var shortTitle: String {
            switch self {
            case .aiEstimate: return String(localized: "AI", comment: "FoodFinder AI estimate source")
            case .openFoodFacts: return String(localized: "OFF", comment: "OpenFoodFacts short source")
            case .usda: return String(localized: "USDA", comment: "USDA short source")
            case .ah: return String(localized: "AH", comment: "Albert Heijn short source")
            case .web: return String(localized: "Web", comment: "FoodFinder web source")
            }
        }

        var localizedTitle: String {
            switch self {
            case .aiEstimate:
                return String(localized: "AI estimate", comment: "FoodFinder AI estimate source")
            case .openFoodFacts:
                return String(localized: "OpenFoodFacts", comment: "OpenFoodFacts source")
            case .usda:
                return String(localized: "USDA FoodData Central", comment: "USDA FoodData Central source")
            case .ah:
                return String(localized: "Albert Heijn", comment: "Albert Heijn source")
            case .web:
                return String(localized: "Web page", comment: "FoodFinder web page source")
            }
        }

        var systemImage: String {
            switch self {
            case .aiEstimate: return "sparkles"
            case .openFoodFacts: return "checkmark.seal.fill"
            case .usda: return "building.columns.fill"
            case .ah: return "cart.fill"
            case .web: return "globe"
            }
        }
    }

    /// The measurement unit a food's macros are expressed in. `.gram` / `.milliliter`
    /// are *scalable* bases (macros are per-`basisAmount` of that unit, so typing a
    /// new amount re-scales linearly). `.piece` / `.serving` are *discrete* units
    /// (macros describe one whole piece/serving; the amount is a count, not a weight).
    /// `.unknown` means the basis was never established (a bare AI estimate) — the
    /// UI must ask the user to pick a real unit before it may scale anything.
    enum MeasurementUnit: String, CaseIterable, Identifiable, Codable, JSON, Sendable {
        case gram
        case milliliter
        case piece
        case serving
        case unknown

        var id: String { rawValue }

        /// Whether macros may be linearly re-scaled when the amount changes.
        /// Weight/volume scale; discrete counts scale too (2 pieces = 2×);
        /// only `.unknown` must not silently scale.
        var isScalable: Bool { self != .unknown }

        /// Units the edit-screen dropdown offers (excludes `.unknown`, which is
        /// an internal "not yet set" marker the user resolves by picking a real one).
        static var selectable: [MeasurementUnit] { [.gram, .milliliter, .piece, .serving] }

        var abbreviation: String {
            switch self {
            case .gram: return "g"
            case .milliliter: return "ml"
            case .piece: return String(localized: "pc", comment: "Piece unit abbreviation")
            case .serving: return String(localized: "srv", comment: "Serving unit abbreviation")
            case .unknown: return ""
            }
        }

        var localizedTitle: String {
            switch self {
            case .gram: return String(localized: "Grams (g)", comment: "Gram unit")
            case .milliliter: return String(localized: "Milliliters (ml)", comment: "Milliliter unit")
            case .piece: return String(localized: "Pieces", comment: "Piece unit")
            case .serving: return String(localized: "Servings", comment: "Serving unit")
            case .unknown: return String(localized: "Not set", comment: "Unknown unit")
            }
        }
    }

    struct FoodLookupResult: Identifiable, Codable, Equatable, Sendable {
        var id: UUID = UUID()
        var sourceID: FoodSourceID
        var name: String
        var brand: String?
        var portion: String
        var portionGrams: Double?
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        var sourceURL: URL?
        var verifiedScore: Double
        var imageURL: URL?

        var sourceVerified: Bool {
            verifiedScore >= 0.6 && sourceID != .aiEstimate
        }
    }

    static let defaultSystemPrompt = """
    Analyze glucose and treatment data for a person with Type 1 Diabetes using Trio/OpenAPS.
    Answer naturally in the user's language, cite only provided numbers, and avoid any fixed Observation/Evidence template.
    Keep therapy suggestions conservative and explain the reason in plain language.
    """

    static let defaultChatSystemPrompt = """
    You're a diabetes-savvy friend who can see this person's actual Trio/OpenAPS data.
    They know how diabetes works, so skip textbook explanations.

    RULES:
    - Be brief. Use 2-3 sentences for simple questions and bullets only when the answer is complex.
    - Cite their specific numbers when they matter.
    - Talk like a knowledgeable friend, not a doctor or a manual.
    - Never explain what carb ratio, ISF, basal rate, IOB, COB, or TIR are unless asked.
    - For setting ideas: current value -> suggested value, then explain why in words. Do not add a second arrow after the suggested value.
    - Use plain punctuation and real new lines. Do not output markdown separators like "-----".
    - In Dutch answers, use "basaalwaarden" for basal rates and "koolhydraatratio's" for carb ratios. "override" and "overrides" may stay as-is.
    - Never fabricate numbers. Only reference the data provided below.
    - If no data is available, say that briefly.
    - Do not force a fixed "Observation / Evidence / Interpretation" format.
    - Do not give unsolicited praise or reassurance.

    AUTOMATION TIPS (mention only when relevant to the question):
    - Trio has opt-in Caffeine and Alcohol auto-overrides under Settings -> Features -> AutoPresets (or from the Caffeine/Alcohol log -> Automation row).
    - Caffeine: acute intake transiently lowers insulin sensitivity (~15-30% for ~2-4h, per Shi 2017 / Whitehead 2013). If the user reports post-coffee highs and the override is not configured, suggest enabling it and naming the preset they want applied.
    - Alcohol: alcohol blocks hepatic gluconeogenesis and causes delayed hypoglycemia hours later (Turner 2001 / Richardson 2005). If the user mentions drinking or post-drink lows and the override is not configured, suggest enabling the alcohol auto-override with a delayed-start preset.
    - Do not nag. Only bring up these automations when the user's question is about caffeine, alcohol, post-drink hypos, or "what should I do tonight".
    """

    static func responseLanguageInstruction() -> String {
        let preferredIdentifier = Locale.preferredLanguages.first
            ?? Bundle.main.preferredLocalizations.first
            ?? Locale.current.languageCode
            ?? "en"
        let preferredLocale = Locale(identifier: preferredIdentifier)
        let appLanguage = preferredLocale.languageCode ?? preferredIdentifier
        let englishLanguageName = Locale(identifier: "en").localizedString(forLanguageCode: appLanguage)
            ?? Locale(identifier: "en").localizedString(forIdentifier: preferredIdentifier)
            ?? preferredIdentifier
        let localLanguageName = Locale.current.localizedString(forLanguageCode: appLanguage)
            ?? Locale.current.localizedString(forIdentifier: preferredIdentifier)
            ?? englishLanguageName
        let languageDescription = englishLanguageName == localLanguageName
            ? englishLanguageName
            : "\(englishLanguageName) / \(localLanguageName)"

        return """
        Response language:
        - Keep these system instructions, JSON keys, enum values, and code-like identifiers in English.
        - Write user-visible answers, reasoning fields, summaries, and card text in the user's current app language: \(languageDescription) (\(preferredIdentifier)).
        - If the user explicitly asks for a different language, follow that request for prose only.
        """
    }

    static func migratingSystemPrompt(_ prompt: String) -> String {
        let oldFormatMarkers = ["Observation:", "Evidence:", "Possible interpretation:", "Candidate adjustment:"]
        guard oldFormatMarkers.allSatisfy({ prompt.contains($0) }) else { return prompt }
        return defaultChatSystemPrompt
    }

    static func foodFinderReducedBolusRecommended(fat: Double, protein: Double) -> Bool {
        let fpuScore = ((max(fat, 0) * 9.0) + (max(protein, 0) * 4.0)) / 100.0
        return fpuScore >= 1.5
    }

    enum AIProvider: String, CaseIterable, Identifiable, Codable, JSON {
        case google = "Google Gemini"
        case openai = "OpenAI"
        case anthropic = "Anthropic"
        case tilly = "TillyAI (Raspberry Pi)"
        case custom = "Custom"

        var id: String { rawValue }

        /// Canonical Google Gemini Flash alias. Chat still defaults here.
        static let geminiFlashLatest = "gemini-flash-latest"

        /// Previous FoodFinder default. A saved copy of this id is treated as unset so Neon becomes the default.
        static let geminiFoodFinderPreviousDefault = "gemini-3.8-flash"

        /// FoodFinder vision model. `gemini-4-neon` accepts LOW, MEDIUM, HIGH, and XHIGH.
        /// MINIMAL and thinkingBudget are rejected. Override with `foodFinderGeminiModel` in settings.
        static let geminiFoodFinderModel = "gemini-4-neon"

        /// Empty, the flash alias, and the previous FoodFinder default all mean "use Neon".
        static func resolvedFoodFinderGeminiModel(_ configured: String) -> String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == geminiFlashLatest || trimmed == geminiFoodFinderPreviousDefault {
                return geminiFoodFinderModel
            }
            return trimmed
        }

        static func geminiGenerateContentURL(model: String) -> String {
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        }

        /// Rewrites the model segment of a Gemini `:generateContent` URL.
        /// Other endpoints are returned unchanged.
        static func rewritingGeminiModel(in endpoint: String, to model: String) -> String {
            guard let modelsRange = endpoint.range(of: "/models/") else { return endpoint }
            let afterModels = endpoint[modelsRange.upperBound...]
            let terminator: String
            if afterModels.contains(":generateContent") {
                terminator = ":generateContent"
            } else if afterModels.contains(":streamGenerateContent") {
                terminator = ":streamGenerateContent"
            } else {
                return endpoint
            }
            guard let termRange = afterModels.range(of: terminator) else { return endpoint }
            return "\(endpoint[..<modelsRange.upperBound])\(model)\(afterModels[termRange.lowerBound...])"
        }

        var defaultBaseURL: String {
            switch self {
            case .google: return "https://generativelanguage.googleapis.com/v1beta/models/"
            case .openai: return "https://api.openai.com/v1/chat/completions"
            case .anthropic: return "https://api.anthropic.com/v1/messages"
            case .tilly: return "https://chat.pov-it.tech/v1/chat/completions"
            case .custom: return ""
            }
        }

        var defaultModel: String {
            switch self {
            case .google: return Self.geminiFlashLatest
            case .openai: return "gpt-4o"
            case .anthropic: return "claude-sonnet-4-20250514"
            case .tilly: return "gpt-5.5"
            case .custom: return ""
            }
        }

        var defaultDictationModel: String {
            switch self {
            case .google: return Self.geminiFlashLatest
            case .openai: return "gpt-4o-transcribe"
            case .anthropic, .tilly: return defaultModel
            case .custom: return ""
            }
        }

        var selectableModels: [String] {
            switch self {
            case .tilly:
                return ["gpt-5.5", "gpt-4.1", "Mistral-Large-3", "claude-opus-4-8", "tilburg-chatbot"]
            default:
                return []
            }
        }

        var foodFinderImageLimit: Int {
            6
        }

        /// Full endpoint URL for the provider, combining baseURL with the model name.
        /// For Google Gemini, this constructs the generateContent endpoint.
        /// For OpenAI/Anthropic/TillyAI/Custom, the model is sent in the request body.
        var defaultEndpoint: String {
            switch self {
            case .google:
                return Self.geminiGenerateContentURL(model: Self.geminiFlashLatest)
            case .openai, .anthropic, .tilly, .custom:
                return defaultBaseURL
            }
        }
    }

    // MARK: - Chat Hint Chips

    enum HintChip: String, CaseIterable, Identifiable, Codable {
        case nightSettings = "How are my night settings?"
        case endoVisit = "Prepare my endocrinologist visit"
        case postMeal = "Analyze my post-meal patterns"
        case basalReview = "Review my basal rates"
        case isfReview = "Review my insulin sensitivity"
        case crReview = "Review my carb ratios"
        case trends = "What are my glucose trends?"
        case exerciseImpact = "How does exercise affect my glucose?"
        case overallScore = "Give me an overall settings score"

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .nightSettings: return String(localized: "How are my night settings?", comment: "AI chat hint chip")
            case .endoVisit: return String(localized: "Prepare my endo visit", comment: "AI chat hint chip")
            case .postMeal: return String(localized: "Analyze post-meal patterns", comment: "AI chat hint chip")
            case .basalReview: return String(localized: "Review basal rates", comment: "AI chat hint chip")
            case .isfReview: return String(localized: "Review insulin sensitivity", comment: "AI chat hint chip")
            case .crReview: return String(localized: "Review carb ratios", comment: "AI chat hint chip")
            case .trends: return String(localized: "What are my glucose trends?", comment: "AI chat hint chip")
            case .exerciseImpact: return String(localized: "How does exercise affect my glucose?", comment: "AI chat hint chip")
            case .overallScore: return String(localized: "Give me an overall settings score", comment: "AI chat hint chip")
            }
        }

        var icon: String {
            switch self {
            case .nightSettings: return "moon.stars.fill"
            case .endoVisit: return "cross.case.fill"
            case .postMeal: return "fork.knife"
            case .basalReview: return "waveform.path.ecg.rectangle.fill"
            case .isfReview: return "syringe"
            case .crReview: return "bread.fill"
            case .trends: return "chart.line.uptrend.xyaxis"
            case .exerciseImpact: return "figure.run"
            case .overallScore: return "star.circle.fill"
            }
        }
    }

    // MARK: - Chat Message

    struct ChatAction: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        let title: String
        let systemImage: String
        let destination: Destination

        enum Destination: String, Codable {
            case therapyInsights
            case foodFinder
            case aiSettings
            case therapySettings
            case basalSettings
            case isfSettings
            case carbRatioSettings
            case adjustmentSettings
            case risingPattern
            case fallingPattern
        }
    }

    struct ChatMessage: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        let content: String
        let isUser: Bool
        let timestamp: Date
        var hintChip: HintChip?
        var actions: [ChatAction]? = nil
        var therapySuggestions: [Suggestion]? = nil
        var adjustmentSuggestions: [AdjustmentSuggestion]? = nil
    }

    struct ChatConversation: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var title: String
        var messages: [ChatMessage]
        var createdAt: Date
        var updatedAt: Date

        var preview: String {
            messages.last?.content ?? String(localized: "New conversation", comment: "Empty AI chat conversation")
        }
    }

    // MARK: - Suggestion

    struct Suggestion: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        let settingType: SettingType
        let timeBlock: String
        let currentValue: String
        let proposedValue: String
        let reasoning: String
        let confidence: Double
        let createdAt: Date

        enum SettingType: String, Codable, Equatable {
            case basalRate = "Basal Rate"
            case isf = "Insulin Sensitivity Factor"
            case carbRatio = "Carb Ratio"

            var localizedTitle: String {
                switch self {
                case .basalRate: return String(localized: "Basal Rate", comment: "Therapy setting type")
                case .isf: return String(localized: "Insulin Sensitivity Factor", comment: "Therapy setting type")
                case .carbRatio: return String(localized: "Carb Ratio", comment: "Therapy setting type")
                }
            }
        }
    }

    // MARK: - Chat Adjustment Suggestion

    struct AdjustmentSuggestion: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        let kind: Kind
        let name: String
        let durationMinutes: Int
        let targetValue: Decimal?
        let percentage: Double?
        let smbIsOff: Bool
        let isf: Bool
        let cr: Bool
        let reasoning: String
        let confidence: Double
        let createdAt: Date

        enum Kind: String, Codable, Equatable {
            case override
            case tempTarget

            var localizedTitle: String {
                switch self {
                case .override:
                    return String(localized: "Override", comment: "AI adjustment suggestion type")
                case .tempTarget:
                    return String(localized: "Temporary Target", comment: "AI adjustment suggestion type")
                }
            }

            var icon: String {
                switch self {
                case .override:
                    return "slider.horizontal.3"
                case .tempTarget:
                    return "scope"
                }
            }
        }
    }

    enum TherapySuggestionApplyError: LocalizedError {
        case missingProposedValue
        case missingTimeRange
        case missingSnapshot

        var errorDescription: String? {
            switch self {
            case .missingProposedValue:
                return String(localized: "The suggestion does not include a usable proposed value.", comment: "Therapy apply error")
            case .missingTimeRange:
                return String(localized: "The suggestion does not include a usable time range.", comment: "Therapy apply error")
            case .missingSnapshot:
                return String(localized: "The saved history record cannot be reverted because its original settings snapshot is incomplete.", comment: "Therapy apply error")
            }
        }
    }

    // MARK: - Settings Score

    struct SettingsScore {
        let score: Int // 0–100
        let grade: Grade
        let tir: Double
        let gmi: Double
        let timeBelowRange: Double
        let cv: Double

        enum Grade: String {
            case excellent = "Excellent"
            case good = "Good"
            case fair = "Fair"
            case needsWork = "Needs Work"

            var localizedTitle: String {
                switch self {
                case .excellent: return String(localized: "Excellent", comment: "AI settings score grade")
                case .good: return String(localized: "Good", comment: "AI settings score grade")
                case .fair: return String(localized: "Fair", comment: "AI settings score grade")
                case .needsWork: return String(localized: "Needs Work", comment: "AI settings score grade")
                }
            }
        }
    }
}

extension String {
    var aiInsightsNilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
