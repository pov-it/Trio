import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import Vision

extension AIInsights {
    /// One place a food's numbers came from. A meal item can carry several.
    struct FoodSourceCitation: Identifiable, Codable, Equatable, Sendable {
        var id: String
        var source: FoodSourceID
        var domain: String
        var url: URL?
        var score: Double
        var title: String?
        /// Nutrition this source reports, for `referenceGrams` of the food (as is when that is nil). Lets the user
        /// compare sources and pick one. Nil on older saves and on links that came without numbers.
        var carbs: Double? = nil
        var fat: Double? = nil
        var protein: Double? = nil
        var fiber: Double? = nil
        var calories: Double? = nil
        var referenceGrams: Double? = nil

        var hasMacros: Bool {
            carbs != nil && calories != nil
        }

        var badgeTitle: String {
            switch source {
            case .web, .aiEstimate:
                return domain.isEmpty ? source.shortTitle : domain
            case .openFoodFacts, .usda, .ah:
                return source.shortTitle
            }
        }

        /// Citation built from the single source fields older meals stored.
        static func legacy(from item: FoodItem) -> FoodSourceCitation {
            let url = item.sourceURL
            let domain = url.flatMap { FoodFinderGrounding.domain(of: $0) } ?? item.source.shortTitle
            return FoodSourceCitation(
                id: url?.absoluteString ?? "\(item.source.rawValue)-\(item.id.uuidString)",
                source: item.source,
                domain: domain,
                url: url,
                score: item.sourceScore ?? (item.source == .aiEstimate ? 0.2 : 0.6),
                title: item.sourceName
            )
        }
    }

    /// Which photo engines a scan is allowed to start. `.cloud` does not also run on-device.
    struct FoodFinderPhotoPlan: Equatable, Sendable {
        var runsCloud: Bool
        var runsOnDevice: Bool

        static func make(
            preference: FoodFinderPhotoEnginePreference,
            hasAPIKey: Bool,
            onDeviceReady: Bool
        ) -> FoodFinderPhotoPlan {
            switch preference {
            case .cloud:
                return FoodFinderPhotoPlan(runsCloud: hasAPIKey, runsOnDevice: false)
            case .onDevice:
                return FoodFinderPhotoPlan(runsCloud: false, runsOnDevice: true)
            case .automatic:
                if hasAPIKey {
                    return FoodFinderPhotoPlan(runsCloud: true, runsOnDevice: onDeviceReady)
                }
                return FoodFinderPhotoPlan(runsCloud: false, runsOnDevice: true)
            }
        }
    }

    /// Strict all-words queries for Search-a-licious, longest first.
    enum FoodFinderSearchQuery {
        static func words(_ text: String?) -> [String] {
            guard let text else { return [] }
            return text
                .lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { $0.count > 1 }
        }

        /// Drops a trailing word after each empty result. A brand-plus-name query also retries the name alone.
        static func attempts(brand: String?, name: String) -> [String] {
            let brandWords = words(brand)
            let nameWords = words(name)
            var combined: [String] = []
            var seen = Set<String>()
            for word in brandWords + nameWords where seen.insert(word).inserted {
                combined.append(word)
            }
            guard !combined.isEmpty else { return [] }

            var queries: [String] = []
            var current = combined
            while !current.isEmpty {
                let phrase = current.joined(separator: " ")
                if !queries.contains(phrase) {
                    queries.append(phrase)
                }
                if current.count == 1 { break }
                current.removeLast()
            }
            if !brandWords.isEmpty, !nameWords.isEmpty {
                let namePhrase = nameWords.joined(separator: " ")
                if !queries.contains(namePhrase) {
                    queries.append(namePhrase)
                }
            }
            return queries
        }
    }

    /// Keyless Open Food Facts text search. `/api/v2/search?search_terms` ignores the query string.
    enum FoodFinderSearchALicious {
        static let endpoint = URL(string: "https://search.openfoodfacts.org/search")!

        static func url(query: String, langs: String = "nl", pageSize: Int = 5) -> URL? {
            var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            components?.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "langs", value: langs),
                URLQueryItem(name: "page_size", value: String(pageSize))
            ]
            return components?.url
        }

        static func products(matching name: String, brand: String? = nil, langs: String = "nl") async throws -> [[String: Any]] {
            let attempts = FoodFinderSearchQuery.attempts(brand: brand, name: name)
            let phrases = attempts.isEmpty ? [name] : attempts
            for phrase in phrases {
                let hits = try await FoodFinderSignpost.measure("FoodFinder.searchalicious") {
                    try await fetchProducts(query: phrase, langs: langs)
                }
                if !hits.isEmpty { return hits }
            }
            return []
        }

        static func lookupResults(from products: [[String: Any]], fallbackName: String) -> [FoodLookupResult] {
            products.compactMap { lookupResult(from: $0, fallbackName: fallbackName) }
        }

        static func lookupResult(from product: [String: Any], fallbackName: String) -> FoodLookupResult? {
            let nutriments = product["nutriments"] as? [String: Any] ?? [:]
            guard !nutriments.isEmpty else { return nil }
            let name = string(product["product_name"]) ?? string(product["product_name_nl"]) ?? fallbackName
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let code = string(product["code"]) ?? ""
            let brands = brandsText(product["brands"])
            let completeness = min(1, max(0.35, number(product["completeness"] ?? product["nutrition_data_completeness"])))
            let sourceURL: URL? = {
                if let raw = string(product["url"]), let url = URL(string: raw) { return url }
                if !code.isEmpty { return URL(string: "https://world.openfoodfacts.org/product/\(code)") }
                return nil
            }()
            // Search-a-licious returns per-100 g figures. Store them against 100 g so a later scale uses the eaten weight.
            return FoodLookupResult(
                sourceID: .openFoodFacts,
                name: name,
                brand: brands,
                portion: "100 g",
                portionGrams: 100,
                carbs: number(nutriments["carbohydrates_100g"]),
                fat: number(nutriments["fat_100g"]),
                protein: number(nutriments["proteins_100g"]),
                fiber: number(nutriments["fiber_100g"]),
                calories: number(nutriments["energy-kcal_100g"]),
                sourceURL: sourceURL,
                verifiedScore: completeness,
                imageURL: string(product["image_url"]).flatMap(URL.init(string:))
            )
        }

        private static func fetchProducts(query: String, langs: String) async throws -> [[String: Any]] {
            guard let url = url(query: query, langs: langs) else { return [] }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("TrioFoodFinder/1.0 (https://github.com/pov-it/Trio)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let data = try await dataWithOneTimeoutRetry(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            let hits = json["hits"] as? [[String: Any]] ?? json["products"] as? [[String: Any]] ?? []
            return hits.compactMap { hit in
                if let source = hit["_source"] as? [String: Any] { return source }
                return hit
            }
        }
    }

    /// Nutrition the web-grounded model reports, per 100 g, plus the page it cited.
    struct FoodFinderWebNutritionItem: Equatable, Sendable {
        var name: String
        var carbsPer100g: Double
        var fatPer100g: Double
        var proteinPer100g: Double
        var fiberPer100g: Double
        var kcalPer100g: Double
        var sourceURL: URL?
    }

    enum FoodFinderWebNutrition {
        static func items(from text: String) -> [FoodFinderWebNutritionItem] {
            guard let fragment = jsonFragment(in: text),
                  let data = fragment.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data)
            else { return [] }
            let rows: [[String: Any]]
            if let array = json as? [[String: Any]] {
                rows = array
            } else if let object = json as? [String: Any] {
                rows = object["items"] as? [[String: Any]] ?? []
            } else {
                rows = []
            }
            return rows.compactMap { row in
                let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !name.isEmpty else { return nil }
                return FoodFinderWebNutritionItem(
                    name: name,
                    carbsPer100g: number(row["carbs_100g"] ?? row["carbohydrates_100g"] ?? row["carbs"]),
                    fatPer100g: number(row["fat_100g"] ?? row["fat"]),
                    proteinPer100g: number(row["protein_100g"] ?? row["proteins_100g"] ?? row["protein"]),
                    fiberPer100g: number(row["fiber_100g"] ?? row["fiber"]),
                    kcalPer100g: number(row["kcal_100g"] ?? row["energy-kcal_100g"] ?? row["calories"]),
                    sourceURL: (row["source_url"] as? String).flatMap(URL.init(string:))
                )
            }
        }

        /// `store` is a supermarket already known from the user's text; otherwise `inferStore` asks the model to
        /// name it from the photos and the foods, so the whole meal uses that one shop's numbers.
        static func prompt(for items: [FoodItem], store: FoodFinderStore? = nil, inferStore: Bool = false) -> String {
            let lines = items.map { item -> String in
                let brand = item.sourceBrand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let portion = item.portion
                if brand.isEmpty {
                    return "- \(item.name) (\(portion))"
                }
                return "- \(brand) \(item.name) (\(portion))"
            }.joined(separator: "\n")
            var storeLine = ""
            if let store {
                storeLine = "These foods were bought at \(store.name). For every food, use the product page on "
                    + "\(store.domains.first ?? store.name) when that shop sells it, and another site only when it does not. "
            } else if inferStore {
                storeLine = "If the photos or the foods show which supermarket the products come from (packaging, logo, bag, receipt), "
                    + "name it in \"store\" and use that supermarket's own website for every food when it lists it. "
                    + "Leave \"store\" empty when you are not sure. "
            }
            return """
            Find published nutrition facts for each food below. Use web search and open the pages that state the numbers. \
            Any website is fine. Do not invent values when a page does not give them. \
            \(storeLine)You may return the same food more than once, each time from a different website (at most three sites per food), \
            so the numbers can be compared. \
            Return ONLY JSON: {"store":"","items":[{"name":"","carbs_100g":0,"fat_100g":0,"protein_100g":0,"fiber_100g":0,"kcal_100g":0,"source_url":""}]}
            Foods:
            \(lines)
            """
        }

        /// The supermarket the model named, if any.
        static func store(from text: String) -> String? {
            guard let fragment = jsonFragment(in: text),
                  let data = fragment.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let raw = (object["store"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty
            else { return nil }
            return raw
        }
    }

    /// A supermarket chain, used to keep one meal on one shop's numbers.
    struct FoodFinderStore: Equatable, Sendable {
        var key: String
        var name: String
        /// Words that name the shop in text, lowercased.
        var aliases: [String]
        var domains: [String]

        func matches(domain: String) -> Bool {
            let host = domain.lowercased()
            return domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    enum FoodFinderStores {
        static let all: [FoodFinderStore] = [
            FoodFinderStore(key: "ah", name: "Albert Heijn", aliases: ["albert heijn", "ah", "ah nl", "appie"], domains: ["ah.nl"]),
            FoodFinderStore(key: "jumbo", name: "Jumbo", aliases: ["jumbo"], domains: ["jumbo.com"]),
            FoodFinderStore(key: "lidl", name: "Lidl", aliases: ["lidl"], domains: ["lidl.nl", "lidl.be", "lidl.com"]),
            FoodFinderStore(key: "aldi", name: "Aldi", aliases: ["aldi"], domains: ["aldi.nl", "aldi.be"]),
            FoodFinderStore(key: "plus", name: "Plus", aliases: ["plus supermarkt", "plus nl"], domains: ["plus.nl"]),
            FoodFinderStore(key: "dirk", name: "Dirk", aliases: ["dirk van den broek", "dirk nl"], domains: ["dirk.nl"]),
            FoodFinderStore(key: "picnic", name: "Picnic", aliases: ["picnic"], domains: ["picnic.app"]),
            FoodFinderStore(key: "coop", name: "Coop", aliases: ["coop supermarkt", "coop nl"], domains: ["coop.nl"]),
            FoodFinderStore(key: "spar", name: "Spar", aliases: ["spar"], domains: ["spar.nl"]),
            FoodFinderStore(key: "hoogvliet", name: "Hoogvliet", aliases: ["hoogvliet"], domains: ["hoogvliet.com"]),
            FoodFinderStore(key: "vomar", name: "Vomar", aliases: ["vomar"], domains: ["vomar.nl"]),
            FoodFinderStore(key: "ekoplaza", name: "Ekoplaza", aliases: ["ekoplaza"], domains: ["ekoplaza.nl"]),
            FoodFinderStore(key: "delhaize", name: "Delhaize", aliases: ["delhaize"], domains: ["delhaize.be"]),
            FoodFinderStore(key: "colruyt", name: "Colruyt", aliases: ["colruyt"], domains: ["colruyt.be"])
        ]

        private static func normalized(_ text: String) -> String {
            let mapped = text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
            return " " + String(mapped).split(separator: " ").joined(separator: " ") + " "
        }

        /// The shop named first in `text`, matching whole words only.
        static func detect(in text: String?) -> FoodFinderStore? {
            guard let text, !text.isEmpty else { return nil }
            let haystack = normalized(text)
            var best: (store: FoodFinderStore, position: Int)?
            for store in all {
                for alias in store.aliases {
                    guard let range = haystack.range(of: " " + alias + " ") else { continue }
                    let position = haystack.distance(from: haystack.startIndex, to: range.lowerBound)
                    if best == nil || position < best!.position {
                        best = (store, position)
                    }
                }
            }
            return best?.store
        }

        static func store(forDomain domain: String) -> FoodFinderStore? {
            all.first { $0.matches(domain: domain) }
        }

        /// Whether a lookup came from a different shop than `store`. Such a hit stays visible but is never the pick.
        static func isOtherStore(_ lookup: FoodLookupResult, than store: FoodFinderStore) -> Bool {
            if lookup.sourceID == .ah { return store.key != "ah" }
            if let found = detect(in: lookup.brand), found.key != store.key { return true }
            if let url = lookup.sourceURL, let found = self.store(forDomain: FoodFinderGrounding.domain(of: url)), found.key != store.key {
                return true
            }
            return false
        }

        static func matches(_ lookup: FoodLookupResult, store: FoodFinderStore) -> Bool {
            if lookup.sourceID == .ah { return store.key == "ah" }
            if let found = detect(in: lookup.brand), found.key == store.key { return true }
            if let url = lookup.sourceURL, store.matches(domain: FoodFinderGrounding.domain(of: url)) { return true }
            return false
        }
    }

    enum FoodFinderGrounding {
        struct Citation: Equatable, Sendable {
            var url: URL
            var title: String?
            var domain: String
        }

        static func citations(from responseJSON: [String: Any]) -> [Citation] {
            var found: [Citation] = []
            let candidates = responseJSON["candidates"] as? [[String: Any]] ?? []
            for candidate in candidates {
                let metadata = candidate["groundingMetadata"] as? [String: Any] ?? [:]
                let chunks = metadata["groundingChunks"] as? [[String: Any]] ?? []
                for chunk in chunks {
                    if let web = chunk["web"] as? [String: Any] {
                        append(urlString: web["uri"] as? String, title: web["title"] as? String, to: &found)
                    }
                }
                let urlMetadata = candidate["urlContextMetadata"] as? [String: Any] ?? [:]
                let rows = urlMetadata["urlMetadata"] as? [[String: Any]] ?? []
                for row in rows {
                    let raw = (row["retrievedUrl"] as? String) ?? (row["uri"] as? String) ?? (row["url"] as? String)
                    append(urlString: raw, title: row["title"] as? String, to: &found)
                }
            }
            return found
        }

        static func domain(of url: URL) -> String {
            var host = (url.host ?? "").lowercased()
            if host.hasPrefix("www.") {
                host.removeFirst(4)
            }
            return host
        }

        /// Google Search often returns a redirect host. Prefer a readable site name from the chunk title.
        static func badgeDomain(url: URL, title: String?) -> String {
            let host = domain(of: url)
            let redirected = host.contains("vertexaisearch") || host.contains("grounding-api-redirect")
            if redirected || host.isEmpty {
                let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !trimmed.isEmpty { return trimmed }
            }
            return host.isEmpty ? (title ?? "web") : host
        }

        private static func append(urlString: String?, title: String?, to found: inout [Citation]) {
            guard let urlString, let url = URL(string: urlString), url.scheme?.hasPrefix("http") == true else { return }
            if found.contains(where: { $0.url == url }) { return }
            found.append(Citation(url: url, title: title, domain: badgeDomain(url: url, title: title)))
        }
    }

    enum FoodFinderPortions {
        static func grams(in portion: String) -> Double? {
            let pattern = #"(\d+(?:[.,]\d+)?)\s*(g|gram|grams|ml|milliliter|milliliters)\b"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let range = NSRange(portion.startIndex ..< portion.endIndex, in: portion)
            guard let match = regex.firstMatch(in: portion, options: [], range: range),
                  match.numberOfRanges >= 2,
                  let valueRange = Range(match.range(at: 1), in: portion)
            else { return nil }
            return Double(String(portion[valueRange]).replacingOccurrences(of: ",", with: "."))
        }
    }

    enum FoodFinderNameMatch {
        static func score(_ query: String, _ candidate: String) -> Double {
            let left = tokens(query)
            let right = tokens(candidate)
            guard !left.isEmpty, !right.isEmpty else { return 0 }
            let overlap = left.intersection(right).count
            if overlap == 0 { return 0.2 }
            let coverage = Double(overlap) / Double(left.count)
            let union = Double(left.union(right).count)
            let jaccard = union > 0 ? Double(overlap) / union : coverage
            return min(1, max(coverage, jaccard))
        }

        static func tokens(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 })
        }
    }

    /// Applies database and web hits onto one estimated item. A weak name match keeps the estimate and only adds a link.
    /// With a known `store`, that shop's numbers win, and a hit from a different shop stays listed but is not picked.
    enum FoodFinderSourceMerge {
        static func applying(
            lookups: [FoodLookupResult],
            webItems: [FoodFinderWebNutritionItem],
            webCitations: [FoodFinderGrounding.Citation],
            to item: FoodItem,
            store: FoodFinderStore? = nil
        ) -> FoodItem {
            var updated = item
            let ranked = lookups
                .filter { match in
                    guard let store else { return true }
                    return !FoodFinderStores.isOtherStore(match, than: store)
                }
                .map { match -> (FoodLookupResult, Double) in
                    let identity = confirmsBarcode(item, match) ? 1 : FoodFinderNameMatch.score(item.name, match.name)
                    var verified = confirmsBarcode(item, match) ? max(match.verifiedScore, 0.92) : match.verifiedScore
                    if let store, FoodFinderStores.matches(match, store: store) {
                        verified = min(0.98, verified + 0.12)
                    }
                    return (match, verified * identity)
                }
                .filter { $0.1 >= 0.52 }
                .sorted { $0.1 > $1.1 }

            if var best = ranked.first?.0 {
                if confirmsBarcode(item, best) {
                    best.verifiedScore = max(best.verifiedScore, 0.92)
                }
                updated = applyingLookup(best, to: updated)
            }

            for match in lookups where FoodFinderNameMatch.score(item.name, match.name) >= 0.34 {
                updated.citations = FoodFinderSourceMerge.inserting(citation(from: match), into: updated.citations)
            }

            if let grams = FoodFinderPortions.grams(in: item.portion), grams > 0 {
                let scale = grams / 100
                var bestWeb: (citation: FoodSourceCitation, web: FoodFinderWebNutritionItem)?
                for web in webItems {
                    let nameScore = FoodFinderNameMatch.score(item.name, web.name)
                    guard nameScore >= 0.34, web.carbsPer100g > 0 || web.kcalPer100g > 0 else { continue }
                    let domain = web.sourceURL.map { FoodFinderGrounding.badgeDomain(url: $0, title: web.name) } ?? web.name
                    var score = min(0.9, 0.55 + nameScore * 0.35)
                    var eligible = true
                    if let store, let host = web.sourceURL.map({ FoodFinderGrounding.domain(of: $0) }) {
                        if store.matches(domain: host) {
                            score = min(0.97, score + 0.2)
                        } else if FoodFinderStores.store(forDomain: host) != nil {
                            eligible = false
                        }
                    }
                    let citation = FoodSourceCitation(
                        id: web.sourceURL?.absoluteString ?? "web-\(web.name)",
                        source: .web,
                        domain: domain,
                        url: web.sourceURL,
                        score: score,
                        title: web.name,
                        carbs: web.carbsPer100g * scale,
                        fat: web.fatPer100g * scale,
                        protein: web.proteinPer100g * scale,
                        fiber: web.fiberPer100g * scale,
                        calories: web.kcalPer100g * scale,
                        referenceGrams: grams
                    )
                    updated.citations = inserting(citation, into: updated.citations)
                    if eligible, bestWeb == nil || citation.score > bestWeb!.citation.score {
                        bestWeb = (citation, web)
                    }
                }
                if let bestWeb, (updated.sourceScore ?? 0) < bestWeb.citation.score {
                    let web = bestWeb.web
                    updated.carbs = web.carbsPer100g * scale
                    updated.fat = web.fatPer100g * scale
                    updated.protein = web.proteinPer100g * scale
                    updated.fiber = web.fiberPer100g * scale
                    updated.calories = web.kcalPer100g * scale
                    updated.basisUnit = .gram
                    updated.basisAmount = grams
                    updated = applyingPrimary(bestWeb.citation, to: updated)
                }
            }

            for citation in webCitations {
                let haystack = "\(citation.title ?? "") \(citation.domain) \(citation.url.absoluteString)"
                guard FoodFinderNameMatch.score(item.name, haystack) >= 0.34 || webCitations.count == 1 else { continue }
                let attached = FoodSourceCitation(
                    id: citation.url.absoluteString,
                    source: .web,
                    domain: citation.domain,
                    url: citation.url,
                    score: 0.5,
                    title: citation.title
                )
                updated.citations = inserting(attached, into: updated.citations)
                if updated.source == .aiEstimate {
                    updated = applyingPrimary(attached, to: updated)
                }
            }

            if updated.citations.isEmpty, updated.source != .aiEstimate {
                updated.citations = [FoodSourceCitation.legacy(from: updated)]
            }
            return updated
        }

        // MARK: Choosing a source

        /// Whether `citation` is the source the item's numbers currently come from.
        static func isPrimary(_ citation: FoodSourceCitation, of item: FoodItem) -> Bool {
            if let itemURL = item.sourceURL, let url = citation.url { return itemURL == url }
            return citation.source == item.source && (item.sourceName == nil || citation.title == item.sourceName)
        }

        /// Makes sure the source the numbers now come from keeps them, so the user can switch back to it.
        static func snapshotPrimaryMacros(of item: FoodItem) -> FoodItem {
            guard item.source != .aiEstimate else { return item }
            var updated = item
            var citations = updated.citations.isEmpty ? [FoodSourceCitation.legacy(from: item)] : updated.citations
            if let index = citations.firstIndex(where: { isPrimary($0, of: item) }), !citations[index].hasMacros {
                citations[index].carbs = item.carbs
                citations[index].fat = item.fat
                citations[index].protein = item.protein
                citations[index].fiber = item.fiber
                citations[index].calories = item.calories
                citations[index].referenceGrams = FoodFinderPortions.grams(in: item.portion)
            }
            updated.citations = citations
            return updated
        }

        /// The item with the numbers of the chosen source.
        static func applyingOption(_ option: FoodSourceOption, to item: FoodItem) -> FoodItem {
            var updated = applyingPrimary(option.citation, to: snapshotPrimaryMacros(of: item))
            updated.carbs = option.carbs
            updated.fat = option.fat
            updated.protein = option.protein
            updated.fiber = option.fiber
            updated.calories = option.calories
            return updated
        }

        static func applyingLookup(_ lookup: FoodLookupResult, to item: FoodItem) -> FoodItem {
            let existingGrams = FoodFinderPortions.grams(in: item.portion)
            let lookupGrams = lookup.portionGrams
            let scale: Double
            let portion: String
            if let existingGrams, let lookupGrams, lookupGrams > 0 {
                scale = max(0.05, existingGrams / lookupGrams)
                portion = item.portion
            } else {
                scale = 1
                portion = item.portion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? lookup.portion : item.portion
            }
            let basisGrams: Double = {
                if let existingGrams, let lookupGrams, lookupGrams > 0 { return max(0.05, existingGrams) }
                return lookup.portionGrams ?? 0
            }()
            var updated = item
            updated.portion = portion
            updated.carbs = lookup.carbs * scale
            updated.fat = lookup.fat * scale
            updated.protein = lookup.protein * scale
            updated.fiber = lookup.fiber * scale
            updated.calories = lookup.calories * scale
            updated.basisUnit = basisGrams > 0 ? .gram : item.basisUnit
            updated.basisAmount = basisGrams > 0 ? basisGrams : item.basisAmount
            let primary = citation(from: lookup)
            updated = applyingPrimary(primary, to: updated)
            updated.citations = inserting(primary, into: updated.citations)
            return updated
        }

        static func citation(from lookup: FoodLookupResult) -> FoodSourceCitation {
            let domain = lookup.sourceURL.map { FoodFinderGrounding.domain(of: $0) } ?? lookup.sourceID.shortTitle
            return FoodSourceCitation(
                id: lookup.sourceURL?.absoluteString ?? "\(lookup.sourceID.rawValue)-\(lookup.name)",
                source: lookup.sourceID,
                domain: domain,
                url: lookup.sourceURL,
                score: lookup.verifiedScore,
                title: lookup.name,
                carbs: lookup.carbs,
                fat: lookup.fat,
                protein: lookup.protein,
                fiber: lookup.fiber,
                calories: lookup.calories,
                referenceGrams: lookup.portionGrams
            )
        }

        static func insertingMany(_ incoming: [FoodSourceCitation], into citations: [FoodSourceCitation]) -> [FoodSourceCitation] {
            incoming.reduce(citations) { inserting($1, into: $0) }
        }

        static func inserting(_ citation: FoodSourceCitation, into citations: [FoodSourceCitation]) -> [FoodSourceCitation] {
            var copy = citations
            if let index = copy.firstIndex(where: { $0.id == citation.id || ($0.url != nil && $0.url == citation.url) }) {
                let existing = copy[index]
                var kept = citation.score > existing.score ? citation : existing
                let other = citation.score > existing.score ? existing : citation
                if !kept.hasMacros, other.hasMacros {
                    kept.carbs = other.carbs
                    kept.fat = other.fat
                    kept.protein = other.protein
                    kept.fiber = other.fiber
                    kept.calories = other.calories
                    kept.referenceGrams = other.referenceGrams
                }
                copy[index] = kept
            } else {
                copy.append(citation)
            }
            return copy.sorted { $0.score > $1.score }
        }

        static func applyingPrimary(_ citation: FoodSourceCitation, to item: FoodItem) -> FoodItem {
            var updated = item
            updated.source = citation.source
            updated.sourceURL = citation.url
            updated.sourceScore = citation.score
            updated.sourceName = citation.title
            updated.sourceVerified = citation.score >= 0.6 && citation.source != .aiEstimate
            return updated
        }

        /// A product page whose URL contains this item's barcode is that product, even when the names differ.
        static func confirmsBarcode(_ item: FoodItem, _ match: FoodLookupResult) -> Bool {
            guard let code = item.barcode?.filter(\.isNumber), (8 ... 14).contains(code.count) else { return false }
            return match.sourceURL?.absoluteString.contains(code) == true
        }

        private static func bestWebItem(
            for item: FoodItem,
            in webItems: [FoodFinderWebNutritionItem]
        ) -> FoodFinderWebNutritionItem? {
            webItems.max { lhs, rhs in
                FoodFinderNameMatch.score(item.name, lhs.name) < FoodFinderNameMatch.score(item.name, rhs.name)
            }
        }
    }

    /// One source of an ingredient as the source chooser lists it: the site, and its numbers for the eaten portion.
    struct FoodSourceOption: Identifiable, Equatable, Sendable {
        var citation: FoodSourceCitation
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        var isSelected: Bool
        /// Far from the other sources. Shown as a hint, never hidden.
        var deviates: Bool

        var id: String { citation.id }

        var siteName: String {
            switch citation.source {
            case .web:
                return citation.domain.isEmpty ? citation.source.localizedTitle : citation.domain
            case .aiEstimate, .openFoodFacts, .usda, .ah:
                return citation.source.localizedTitle
            }
        }
    }

    enum FoodFinderSourceOptions {
        /// Every source with numbers, best score first, for the item's current portion (before the portion multiplier).
        static func make(for item: FoodItem) -> [FoodSourceOption] {
            let itemGrams = FoodFinderPortions.grams(in: item.portion)
            var options: [FoodSourceOption] = []
            var selectedAssigned = false
            for citation in item.displayCitations {
                let primary = !selectedAssigned && FoodFinderSourceMerge.isPrimary(citation, of: item)
                if primary { selectedAssigned = true }
                if primary {
                    options.append(FoodSourceOption(
                        citation: citation,
                        carbs: item.carbs,
                        fat: item.fat,
                        protein: item.protein,
                        fiber: item.fiber,
                        calories: item.calories,
                        isSelected: true,
                        deviates: false
                    ))
                    continue
                }
                guard citation.hasMacros, let carbs = citation.carbs, let calories = citation.calories else { continue }
                var scale = 1.0
                if let itemGrams, let reference = citation.referenceGrams, reference > 0 {
                    scale = itemGrams / reference
                }
                options.append(FoodSourceOption(
                    citation: citation,
                    carbs: carbs * scale,
                    fat: (citation.fat ?? 0) * scale,
                    protein: (citation.protein ?? 0) * scale,
                    fiber: (citation.fiber ?? 0) * scale,
                    calories: calories * scale,
                    isSelected: false,
                    deviates: false
                ))
            }
            markDeviations(&options)
            return options
        }

        /// A source deviates when carbs or calories are far from the median of all the other sources.
        static func markDeviations(_ options: inout [FoodSourceOption]) {
            guard options.count >= 3 else { return }
            let snapshot = options
            for index in options.indices {
                let others = snapshot.indices.filter { $0 != index }.map { snapshot[$0] }
                let carbMedian = median(others.map(\.carbs))
                let kcalMedian = median(others.map(\.calories))
                let carbOff = abs(snapshot[index].carbs - carbMedian) >= max(4, 0.4 * carbMedian)
                let kcalOff = abs(snapshot[index].calories - kcalMedian) >= max(50, 0.4 * kcalMedian)
                options[index].deviates = carbOff || kcalOff
            }
        }

        private static func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            let mid = sorted.count / 2
            return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
        }
    }

    enum FoodFinderImagePrep {
        /// Longest edge in pixels for the fast vision call. The saved meal keeps the original photo.
        static let fastEstimateMaxPixel = 1280

        static func jpegData(from data: Data, maxPixel: Int = fastEstimateMaxPixel, quality: CGFloat = 0.72) -> Data {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return data }
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: NSNumber(value: maxPixel),
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [AnyHashable: Any]
            let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? Int.max
            let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? Int.max
            if max(pixelWidth, pixelHeight) <= maxPixel, data.count < 700_000, isJPEG(data) {
                return data
            }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return data }
            let out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
                return data
            }
            let compression = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            CGImageDestinationAddImage(destination, image, compression)
            guard CGImageDestinationFinalize(destination) else { return data }
            return out as Data
        }

        private static func isJPEG(_ data: Data) -> Bool {
            data.count > 3 && data[0] == 0xFF && data[1] == 0xD8
        }
    }

    // MARK: - Barcode ingredients

    /// A scanned package is an ingredient identity with nutrition per 100 g/ml. How much of it went into the dish is a
    /// separate estimate, so the package size is never read as the portion.
    enum FoodFinderBarcodeProduct {
        struct Facts: Equatable, Sendable {
            var code: String
            var name: String
            var brand: String?
            /// "g" or "ml": only the label of the reference amount, the numbers are per 100 either way.
            var unit: String
            var carbs: Double
            var fat: Double
            var protein: Double
            var fiber: Double
            var calories: Double
            /// Grams (or ml) of one labelled serving, when the label has one.
            var servingGrams: Double?
            /// Net content as printed, for display only (e.g. "100 ml").
            var packageText: String?
            var packageGrams: Double?

            var referenceLabel: String { "100 \(unit)" }
        }

        static func facts(from product: [String: Any], code: String, fallbackName: String) -> Facts {
            let nutriments = product["nutriments"] as? [String: Any] ?? [:]
            let servingText = text(product["serving_size"])
            let packageText = text(product["quantity"])
            let servingGrams = number(product["serving_quantity"]).flatMap { $0 > 0 ? $0 : nil }
                ?? servingText.flatMap { amount(in: $0) }
            let packageGrams = number(product["product_quantity"]).flatMap { $0 > 0 ? $0 : nil }
                ?? packageText.flatMap { amount(in: $0) }
            let isLiquid = [packageText, servingText].contains { value in
                guard let value else { return false }
                return value.range(of: #"\d\s*(ml|cl|dl|l)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            }

            func per100(_ base: String) -> Double {
                if let direct = number(nutriments["\(base)_100g"]), direct > 0 { return direct }
                if let perServing = number(nutriments["\(base)_serving"]), perServing > 0, let grams = servingGrams, grams > 0 {
                    return perServing / grams * 100
                }
                return 0
            }
            var kcal = per100("energy-kcal")
            if kcal == 0 {
                let kilojoules = per100("energy")
                if kilojoules > 0 { kcal = kilojoules / 4.184 }
            }

            let rawName = text(product["product_name"]) ?? fallbackName
            return Facts(
                code: code,
                name: cleanedName(rawName),
                brand: text(product["brands"])?.components(separatedBy: ",").first?
                    .trimmingCharacters(in: .whitespaces).aiInsightsNilIfEmpty,
                unit: isLiquid ? "ml" : "g",
                carbs: per100("carbohydrates"),
                fat: per100("fat"),
                protein: per100("proteins"),
                fiber: per100("fiber"),
                calories: kcal,
                servingGrams: servingGrams,
                packageText: packageText,
                packageGrams: packageGrams
            )
        }

        /// Product names often end in the net content ("... 100ml"). The model must not read that as the amount used.
        static func cleanedName(_ name: String) -> String {
            let stripped = name.replacingOccurrences(
                of: #"\b\d+(?:[.,]\d+)?\s?(?:ml|cl|dl|l|g|gr|kg)\b"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            let cleaned = stripped
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -,;:/"))
            return cleaned.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
        }

        private static func text(_ value: Any?) -> String? {
            guard let string = value as? String else { return nil }
            return string.trimmingCharacters(in: .whitespacesAndNewlines).aiInsightsNilIfEmpty
        }

        private static func number(_ value: Any?) -> Double? {
            if let double = value as? Double { return double }
            if let int = value as? Int { return Double(int) }
            if let string = value as? String {
                return Double(string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
            }
            if let number = value as? NSNumber { return number.doubleValue }
            return nil
        }

        /// "330 ml", "1,5 l", "75 cl", "250 g", "1 kg" as grams or ml. Nil for anything else ("1 serving", "6 x 33 cl").
        static func amount(in text: String) -> Double? {
            let pattern = #"^\s*(\d+(?:[.,]\d+)?)\s*(kg|g|gr|ml|cl|dl|l)\b"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let range = NSRange(text.startIndex ..< text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, options: [], range: range),
                  let valueRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let value = Double(String(text[valueRange]).replacingOccurrences(of: ",", with: "."))
            else { return nil }
            switch text[unitRange].lowercased() {
            case "kg", "l": return value * 1000
            case "cl": return value * 10
            case "dl": return value * 100
            default: return value
            }
        }

        /// Prompt block for both the cloud and the on-device estimator.
        static func promptContext(items: [FoodItem], facts: [String: Facts]) -> String {
            guard !items.isEmpty else { return "" }
            let lines = items.map { item -> String in
                let info = item.barcode.flatMap { facts[$0] }
                let unit = info?.unit ?? "g"
                var line = "- \(item.name)"
                if let brand = item.sourceBrand?.trimmingCharacters(in: .whitespacesAndNewlines), !brand.isEmpty {
                    line += " (\(brand))"
                }
                if let code = item.barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
                    line += "; barcode \(code)"
                }
                line += String(
                    format: "; per 100 %@: carbs %.1fg, fat %.1fg, protein %.1fg, fiber %.1fg, %.0f kcal",
                    unit, item.carbs, item.fat, item.protein, item.fiber, item.calories
                )
                if let serving = info?.servingGrams {
                    line += String(format: "; label serving %.0f %@", serving, unit)
                }
                if let package = info?.packageText {
                    line += "; package size \(package) (label only, NOT the amount used)"
                }
                return line
            }
            return """


            SCANNED BARCODE PRODUCTS (verified nutrition per 100 g/ml). Each one is an INGREDIENT of this meal, identified by its barcode. \
            The package size says nothing about how much was used or eaten. For each product, estimate the amount that actually ends up \
            in this dish or is eaten, from the photos, the description and normal use (a splash of vinegar, a tablespoon of oil or a pinch of \
            sauce is a few grams, not a whole bottle), and write that amount in grams in the item's portion, for example "1 tbsp (15 g)". \
            Use the whole package only when the user says so or it is a single-serve item clearly eaten whole, such as a candy bar. \
            Return every scanned product exactly once in items, using the product name as given and its barcode in the "barcode" field. \
            Scale carbs, fat, protein, fiber and calories to your estimated portion (per-100 values x grams / 100). Never add a second copy.
            \(lines.joined(separator: "\n"))
            """
        }

        /// Portion text used when the amount eaten is unknown. The row keeps per-100 nutrition until grams are entered.
        static let amountNeededPortion = "Enter amount"

        /// Turns a per-100 reference item into a meal item for the amount actually used.
        /// The model's portion wins when it names grams; otherwise the grams are implied by its own calories or carbs,
        /// then the label serving, then a small single-serve package. A missing amount asks instead of assuming 100 g.
        /// A large package size is never treated as the amount eaten.
        static func assigning(scanned: FoodItem, facts: Facts?, estimate: FoodItem?) -> FoodItem {
            let reference = scanned.basisAmount > 0 ? scanned.basisAmount : 100
            let unit = facts?.unit ?? "g"

            var grams: Double?
            var portion: String?
            if let estimate {
                if let stated = FoodFinderPortions.grams(in: estimate.portion), stated > 0 {
                    grams = stated
                    portion = estimate.portion
                } else if scanned.calories >= 20, estimate.calories > 0 {
                    grams = estimate.calories / scanned.calories * reference
                } else if scanned.carbs >= 5, estimate.carbs > 0 {
                    grams = estimate.carbs / scanned.carbs * reference
                }
            }
            if grams == nil, let serving = facts?.servingGrams, serving > 0 { grams = serving }
            // A bottle or jar is not the amount used. Only a small pack that is normally eaten whole can stand in.
            if grams == nil, let package = facts?.packageGrams, package > 0, package <= 60 {
                grams = package
            }

            var item = scanned
            item.id = estimate?.id ?? scanned.id
            item.basisUnit = unit == "ml" ? .milliliter : .gram
            item.portionMultiplier = estimate?.portionMultiplier ?? scanned.portionMultiplier
            guard let grams else {
                item.portion = amountNeededPortion
                item.basisAmount = reference
                item.carbs = scanned.carbs
                item.fat = scanned.fat
                item.protein = scanned.protein
                item.fiber = scanned.fiber
                item.calories = scanned.calories
                item.portionMultiplier = 0
                return item
            }
            let resolved = min(2000, max(1, grams))
            let scale = resolved / reference
            item.portion = portion ?? "\(Int(resolved.rounded())) \(unit)"
            item.carbs = scanned.carbs * scale
            item.fat = scanned.fat * scale
            item.protein = scanned.protein * scale
            item.fiber = scanned.fiber * scale
            item.calories = scanned.calories * scale
            item.basisAmount = resolved
            return item
        }
    }

    enum FoodFinderBarcodeScan {
        /// EAN/UPC digits visible in a meal photo. Runs off the caller's actor; Vision does the decode.
        static func codes(in data: Data) -> [String] {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return [] }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.ean13, .ean8, .upce, .code128]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([request])
            var codes: [String] = []
            for observation in request.results ?? [] {
                let digits = (observation.payloadStringValue ?? "").filter(\.isNumber)
                guard (8 ... 14).contains(digits.count) else { continue }
                if !codes.contains(digits) { codes.append(digits) }
            }
            return codes
        }
    }

    /// Vertical drag math for the portion control. Up increases the multiplier.
    enum PortionDragMath {
        static func multiplier(
            start: Double,
            translationY: CGFloat,
            pointsPerStep: CGFloat = 28,
            step: Double = 0.1,
            range: ClosedRange<Double>
        ) -> Double {
            guard pointsPerStep > 0, step > 0 else { return min(range.upperBound, max(range.lowerBound, start)) }
            let steps = Double(-translationY / pointsPerStep)
            let raw = start + (steps * step)
            let snapped = (raw / step).rounded() * step
            let clamped = min(range.upperBound, max(range.lowerBound, snapped))
            return (clamped * 1000).rounded() / 1000
        }
    }

    enum FoodFinderSignpost {
        private static let poster = OSSignposter(subsystem: "org.nightscout.Trio", category: "FoodFinder")

        static func measure<T>(_ name: StaticString, _ body: () async throws -> T) async rethrows -> T {
            let state = poster.beginInterval(name)
            defer { poster.endInterval(name, state) }
            return try await body()
        }
    }

    /// The nutrition route publishes `token` as a query parameter and no Authorization scheme.
    /// Header-only calls are not a documented contract, so the token stays in the query.
    enum FoodFinderAHRequest {
        static let acceptsAuthorizationHeader = false
        static let baseURL = "https://foodfinder.pov-it.tech"

        static func nutritionRequest(query: String, token: String, limit: Int = 5) -> URLRequest? {
            nutritionRequest(query: query, token: token, limit: limit, useAuthorizationHeader: acceptsAuthorizationHeader)
        }

        static func nutritionRequest(
            query: String,
            token: String,
            limit: Int = 5,
            useAuthorizationHeader: Bool
        ) -> URLRequest? {
            var components = URLComponents(string: "\(baseURL)/nutrition")
            var items = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(limit))
            ]
            if !useAuthorizationHeader {
                items.append(URLQueryItem(name: "token", value: token))
            }
            components?.queryItems = items
            guard let url = components?.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("TrioFoodFinder/1.0 (https://github.com/pov-it/Trio)", forHTTPHeaderField: "User-Agent")
            if useAuthorizationHeader {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            return request
        }
    }
}

func dataWithOneTimeoutRetry(for request: URLRequest) async throws -> Data {
    do {
        return try await load(request)
    } catch {
        guard isTimeout(error) else { throw error }
        return try await load(request)
    }
}

private func load(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
        return data
    }
    return data
}

private func isTimeout(_ error: Error) -> Bool {
    if let urlError = error as? URLError, urlError.code == .timedOut { return true }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
}

private func string(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func brandsText(_ value: Any?) -> String? {
    if let text = string(value) { return text }
    if let list = value as? [String] {
        let joined = list.compactMap(string).joined(separator: ", ")
        return joined.isEmpty ? nil : joined
    }
    return nil
}

private func number(_ value: Any?) -> Double {
    if let number = value as? NSNumber { return number.doubleValue }
    if let text = value as? String { return Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    return 0
}

private func jsonFragment(in text: String) -> String? {
    let cleaned = text
        .replacingOccurrences(of: "```json", with: "")
        .replacingOccurrences(of: "```JSON", with: "")
        .replacingOccurrences(of: "```", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.first == "{" || cleaned.first == "[" { return cleaned }
    if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
        return String(cleaned[start ... end])
    }
    return nil
}
