//
//  AIInsightsMealGalleryView.swift
//  Trio
//
//  The FoodFinder meal library, shown on the FoodFinder start page: saved
//  meals (kept FoodFinder meals and Trio meal presets), every photographed
//  meal from the durable `MealGalleryStore` and the recent FoodFinder meals.
//  Tapping a meal opens a detail sheet with the larger image, meal name,
//  timestamp, macros, folders and a share card. Portion +/− and
//  "Use in Bolus Calculator" sit at the top; the toolbar shares the meal.
//  Opening FoodFinder or the bolus calculator uses the adjusted portion.
//
//  Chips narrow the meals to the automatic Drinks folder, a folder of
//  `MealFolderStore` (shared by saved and photographed meals) or a meal slot
//  (local hour of `date`). Search matches the meal name and its ingredients;
//  filters (date, carbs, folders/slot) apply on top. Local-first — never
//  waits on sync.
//

import SwiftUI
import UIKit

extension AIInsights {
    /// A saved meal FoodFinder hands to the library: a kept FoodFinder meal, or a Trio meal preset.
    struct LibrarySavedMeal: Identifiable {
        let id: String
        let result: FoodAnalysisResult
        /// False for a Trio meal preset, which has no photo or meal time of its own.
        let isKept: Bool
        /// How often the meal was analysed in FoodFinder under its name. Orders the saved meals.
        var useCount: Int = 0
    }

    /// What the chips above the meals narrow the library to.
    enum LibraryScope: Hashable {
        case all
        /// The automatic folder of `DrinkClassifier`.
        case drinks
        case slot(MealSlot)
        case folder(String)
    }

    /// The meal library on the FoodFinder start page: a search bar and chips, the saved meals for quick tapping,
    /// then every meal newest first. Saved meals (kept FoodFinder meals and Trio meal presets), photographed meals
    /// from `MealGalleryStore` and recent FoodFinder meals share the folders of `MealFolderStore`. Tapping a meal
    /// opens `MealDetailView`. Lives inside the start page's scroll view, so it has no scroll view of its own.
    struct MealLibrarySection: View {
        /// Recent FoodFinder results: shown next to the archived meals (also the ones without a photo) and the
        /// preferred full `FoodItem` list when re-bolusing a recent meal.
        let fallbackResults: [FoodAnalysisResult]
        var savedMeals: [LibrarySavedMeal] = []
        var onOpenInFoodFinder: ((FoodAnalysisResult) -> Void)? = nil
        var onUseInBolusCalculator: ((FoodAnalysisResult) -> Void)? = nil
        var onSaveMeal: ((FoodAnalysisResult) -> Void)? = nil
        /// Removes the saved meal with this `LibrarySavedMeal.id`.
        var onRemoveSavedMeal: ((String) -> Void)? = nil
        /// Deletes a recent FoodFinder meal.
        var onDeleteRecent: ((FoodAnalysisResult) -> Void)? = nil
        /// Glucose units for the meal response charts.
        var units: GlucoseUnits = .mgdL
        var searchFocus: FocusState<Bool>.Binding

        @Environment(\.colorScheme) private var colorScheme

        /// Meals from the gallery archive, newest first.
        @State private var archivedMeals: [DisplayMeal] = []
        @State private var selectedMeal: DisplayMeal?
        /// Meal to hand to the bolus calculator once its detail sheet is gone.
        @State private var pendingBolus: FoodAnalysisResult?
        @State private var isLoading = true
        @State private var filter = GalleryFilter()
        @State private var scope: LibraryScope = .all
        @AppStorage("ai_foodfinder_saved_meals_expanded") private var savedExpanded = false
        @State private var showFilters = false
        @State private var showShareSettings = false
        @State private var showExportSheet = false
        @State private var showDriveSheet = false
        @State private var shareEnabled = MealCompanionPublisher.shared.isShareEnabled
        @State private var folderNames: [String] = []
        @State private var folderAssignments: [String: [String]] = [:]
        @State private var newFolderName: String = ""
        @State private var isAddingFolder = false
        /// Meal to file in the folder being created, when it was started from a meal.
        @State private var newFolderMemberKey: String?
        @State private var renamingFolder: String?
        @State private var renamedFolderName: String = ""

        private static let savedTileWidth: CGFloat = 104
        private static let savedRowHeight: CGFloat = 152
        private static let savedMaxRows = 3

        // MARK: - View model

        /// One meal in the library, built from the gallery store, a recent result or a saved meal.
        struct DisplayMeal: Identifiable, Equatable {
            let id: UUID
            let date: Date
            let mealName: String?
            let totalCarbs: Double
            let totalFat: Double
            let totalProtein: Double
            let totalFiber: Double
            let totalCalories: Double
            let mealSlot: MealSlot
            /// Key the meal is filed under in `MealFolderStore`.
            let memberKey: String
            /// Larger image bytes for the detail view, when the meal still carries its capture.
            let fullImageData: Data?
            /// Per-item carbs (name, adjusted carbs) — from the store snapshot
            /// or the fallback recent result.
            let items: [ItemCarb]
            let snapshots: [GalleryFoodSnapshot]
            /// In the automatic Drinks folder.
            var isDrink: Bool = false
            /// Set for the entries of the saved meals.
            var savedID: String? = nil
            /// A Trio meal preset: no meal time, so date filters and meal slots do not apply.
            var isUndated: Bool = false

            struct ItemCarb: Identifiable, Equatable {
                let id: UUID
                let name: String
                let carbs: Double
            }

            var title: String {
                mealName?.trimmingCharacters(in: .whitespacesAndNewlines).aiInsightsNilIfEmpty
                    ?? items.map(\.name).joined(separator: ", ").aiInsightsNilIfEmpty
                    ?? String(localized: "Meal", comment: "Generic meal title")
            }

            var resolvedResult: FoodAnalysisResult {
                let foodItems: [FoodItem]
                if !snapshots.isEmpty {
                    foodItems = snapshots.map { $0.toFoodItem() }
                } else if !items.isEmpty {
                    foodItems = items.map {
                        FoodItem(name: $0.name, portion: "", carbs: $0.carbs, fat: 0, protein: 0, fiber: 0, calories: 0)
                    }
                } else {
                    foodItems = [
                        FoodItem(
                            name: mealName ?? String(localized: "Meal", comment: "Generic meal title"),
                            portion: "",
                            carbs: totalCarbs,
                            fat: totalFat,
                            protein: totalProtein,
                            fiber: totalFiber,
                            calories: totalCalories
                        )
                    ]
                }
                return FoodAnalysisResult(
                    id: id,
                    items: foodItems,
                    rawResponse: nil,
                    timestamp: date,
                    source: .aiCamera,
                    imageData: fullImageData,
                    mealDescription: mealName,
                    mealName: mealName
                )
            }
        }

        /// Archived meals plus the recent meals the archive does not hold (such as the ones without a photo).
        /// One entry per meal id: the lazy grids require unique ids, and stored lists from earlier builds can repeat one.
        private var historyMeals: [DisplayMeal] {
            let archivedIDs = Set(archivedMeals.map(\.id))
            let recent = fallbackResults
                .filter { !archivedIDs.contains($0.id) }
                .map { Self.makeDisplayMeal(result: $0) }
            return (archivedMeals + recent).aiInsightsUniqued(by: \.id).sorted { $0.date > $1.date }
        }

        /// One entry per meal id, like `historyMeals`; a meal kept under two names shows once, as its newest save.
        /// Most used first: a breakfast eaten every day comes before a one-off. Uses the larger of the FoodFinder
        /// analysis count and the number of meals in the history with the same name; ties go to the latest.
        private var savedDisplayMeals: [DisplayMeal] {
            var historyCounts: [String: Int] = [:]
            for meal in historyMeals {
                historyCounts[MealEventIdentity.normalized(meal.title), default: 0] += 1
            }
            let useCounts = Dictionary(
                savedMeals.map { ($0.id, $0.useCount) },
                uniquingKeysWith: { max($0, $1) }
            )
            func score(_ meal: DisplayMeal) -> Int {
                max(useCounts[meal.savedID ?? ""] ?? 0, historyCounts[MealEventIdentity.normalized(meal.title)] ?? 0)
            }
            return savedMeals.map { saved in
                var meal = Self.makeDisplayMeal(result: saved.result)
                meal.savedID = saved.id
                meal.isUndated = !saved.isKept
                return meal
            }
            .aiInsightsUniqued(by: \.id)
            .sorted { lhs, rhs in
                let l = score(lhs)
                let r = score(rhs)
                if l != r { return l > r }
                if lhs.isUndated != rhs.isUndated { return !lhs.isUndated }
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }

        /// Every meal once: the history, then the saved meals that are not part of it.
        private var libraryMeals: [DisplayMeal] {
            let history = historyMeals
            let ids = Set(history.map(\.id))
            return history + savedDisplayMeals.filter { !ids.contains($0.id) }
        }

        private var savedMemberKeys: Set<String> {
            Set(savedMeals.map { MealFolderStore.memberKey(for: $0.result) })
        }

        private func savedEntryID(for meal: DisplayMeal) -> String? {
            if let savedID = meal.savedID { return savedID }
            return savedMeals.first { MealFolderStore.memberKey(for: $0.result) == meal.memberKey }?.id
        }

        private func folders(of meal: DisplayMeal) -> [String] {
            folderAssignments[meal.memberKey] ?? []
        }

        private func isInFolder(_ meal: DisplayMeal, _ folder: String) -> Bool {
            folders(of: meal).contains { SavedMealFolderStore.same($0, folder) }
        }

        private var isSearching: Bool {
            searchFocus.wrappedValue || !filter.normalizedQuery.isEmpty
        }

        /// Filters beyond the search text, set in the filter sheet.
        private var hasSheetFilters: Bool {
            var other = filter
            other.nameQuery = ""
            return other.isActive
        }

        private func matches(_ meal: DisplayMeal) -> Bool {
            var effective = filter
            if meal.isUndated {
                effective.startDate = nil
                effective.endDate = nil
                effective.mealSlot = nil
            }
            guard effective.matches(displayMealAsItem(meal)) else { return false }
            switch scope {
            case .all:
                return true
            case .drinks:
                return meal.isDrink
            case let .slot(slot):
                return !meal.isUndated && meal.mealSlot == slot
            case let .folder(name):
                return isInFolder(meal, name)
            }
        }

        private var visibleSavedMeals: [DisplayMeal] {
            savedDisplayMeals.filter(matches)
        }

        /// Newest first. Saved meals without a meal time only join once something narrows the list.
        private var listedMeals: [DisplayMeal] {
            let narrowed = isSearching || hasSheetFilters || scope != .all
            return (narrowed ? libraryMeals : historyMeals)
                .filter(matches)
                .sorted { lhs, rhs in
                    if lhs.isUndated != rhs.isUndated { return !lhs.isUndated }
                    return lhs.date > rhs.date
                }
        }

        private var cardFill: Color {
            colorScheme == .dark ? Color.bgDarkerDarkBlue.opacity(0.8) : Color.white
        }

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                if !libraryMeals.isEmpty || !folderNames.isEmpty {
                    searchBar
                    scopeChips
                    if hasSheetFilters {
                        filterChips
                    }
                    if !isSearching, !visibleSavedMeals.isEmpty {
                        savedSection(visibleSavedMeals)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    mealsSection(listedMeals)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isSearching)
            .animation(.easeInOut(duration: 0.25), value: savedExpanded)
            .animation(.easeInOut(duration: 0.2), value: scope)
            .task {
                await loadMeals()
            }
            .sheet(item: $selectedMeal, onDismiss: {
                if let result = pendingBolus {
                    pendingBolus = nil
                    onUseInBolusCalculator?(result)
                }
            }) { meal in
                MealDetailView(
                    meal: meal,
                    result: preferredResult(for: meal),
                    folders: folders(of: meal),
                    knownFolders: folderNames,
                    shareEnabled: shareEnabled,
                    units: units,
                    onOpenInFoodFinder: { result in
                        selectedMeal = nil
                        onOpenInFoodFinder?(result)
                    },
                    onUseInBolusCalculator: { result in
                        pendingBolus = result
                        selectedMeal = nil
                    },
                    onFoldersChanged: { folders in
                        MealFolderStore().setFolders(folders, forMemberKey: meal.memberKey)
                        reloadFolders()
                    }
                )
            }
            .sheet(isPresented: $showFilters) {
                GalleryFilterSheet(filter: $filter, knownTags: folderNames)
            }
            .sheet(isPresented: $showShareSettings) {
                CompanionShareSettingsSheet(isEnabled: $shareEnabled)
            }
            .sheet(isPresented: $showExportSheet) {
                MealGalleryExportSheet()
            }
            .sheet(isPresented: $showDriveSheet) {
                MealDriveSheet()
            }
            .alert(
                String(localized: "New folder", comment: "FoodFinder new saved-meal folder alert title"),
                isPresented: $isAddingFolder
            ) {
                TextField(
                    String(localized: "Folder name", comment: "FoodFinder new saved-meal folder name field"),
                    text: $newFolderName
                )
                Button(String(localized: "Add", comment: "Add meal gallery group")) {
                    addFolder()
                }
                Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {
                    newFolderMemberKey = nil
                }
            }
            .alert(
                String(localized: "Rename folder", comment: "Meal library rename folder alert title"),
                isPresented: Binding(
                    get: { renamingFolder != nil },
                    set: { if !$0 { renamingFolder = nil } }
                )
            ) {
                TextField(
                    String(localized: "Folder name", comment: "FoodFinder new saved-meal folder name field"),
                    text: $renamedFolderName
                )
                Button(String(localized: "Rename", comment: "Meal library rename folder button")) {
                    if let old = renamingFolder {
                        let store = MealFolderStore()
                        store.renameFolder(from: old, to: renamedFolderName)
                        if scope == .folder(old), let renamed = store.folderNames().first(where: {
                            SavedMealFolderStore.same($0, renamedFolderName.trimmingCharacters(in: .whitespacesAndNewlines))
                        }) {
                            scope = .folder(renamed)
                        }
                        reloadFolders()
                    }
                    renamingFolder = nil
                }
                Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {
                    renamingFolder = nil
                }
            }
        }

        // MARK: - Search and chips

        private var searchBar: some View {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        String(localized: "Search name or ingredient", comment: "Meal library search prompt"),
                        text: $filter.nameQuery
                    )
                    .focused(searchFocus)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    if !filter.nameQuery.isEmpty {
                        Button {
                            filter.nameQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Clear search", comment: "Meal library clear search"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))

                if isSearching {
                    Button(String(localized: "Cancel", comment: "Cancel button")) {
                        filter.nameQuery = ""
                        searchFocus.wrappedValue = false
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: hasSheetFilters
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "line.3.horizontal.decrease.circle")
                            .font(.title3)
                    }
                    .accessibilityLabel(String(localized: "Filters", comment: "Meal gallery filters button"))
                    Menu {
                        Button {
                            startNewFolder(for: nil)
                        } label: {
                            Label(
                                String(localized: "New folder", comment: "FoodFinder new saved-meal folder alert title"),
                                systemImage: "folder.badge.plus"
                            )
                        }
                        Button {
                            showExportSheet = true
                        } label: {
                            Label(
                                String(localized: "Export meals", comment: "FoodFinder export meals action"),
                                systemImage: "square.and.arrow.up"
                            )
                        }
                        Button {
                            showDriveSheet = true
                        } label: {
                            Label {
                                Text(verbatim: "Google Drive")
                            } icon: {
                                Image(systemName: driveIcon)
                            }
                        }
                        Button {
                            showShareSettings = true
                        } label: {
                            Label(
                                String(localized: "Companion sharing", comment: "Meal gallery companion-share settings"),
                                systemImage: shareEnabled ? "person.2.fill" : "person.2"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                    }
                    .accessibilityLabel(String(localized: "Library options", comment: "Meal library options menu"))
                }
            }
        }

        private var driveIcon: String {
            let uploader = MealDriveUploader.shared
            if uploader.errorMessage != nil { return "exclamationmark.icloud" }
            return uploader.account == nil ? "icloud.and.arrow.up" : "checkmark.icloud"
        }

        private var scopeChips: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    scopeChip(.all, title: String(localized: "All", comment: "Meal gallery browse-all mode"), systemImage: nil)
                    scopeChip(.drinks, title: DrinkClassifier.folderTitle, systemImage: "cup.and.saucer")
                        .accessibilityHint(Text(String(
                            localized: "Automatic folder with every drink",
                            comment: "Meal library drinks folder accessibility hint"
                        )))
                    ForEach(folderNames, id: \.self) { name in
                        scopeChip(.folder(name), title: name, systemImage: "folder")
                            .contextMenu {
                                folderActions(name)
                            }
                    }
                    ForEach(MealSlot.allCases) { slot in
                        scopeChip(.slot(slot), title: slot.localizedTitle, systemImage: slot.systemImage)
                    }
                    Button {
                        startNewFolder(for: nil)
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "New folder", comment: "FoodFinder new saved-meal folder alert title"))
                }
                .padding(.vertical, 2)
            }
        }

        private func scopeChip(_ value: LibraryScope, title: String, systemImage: String?) -> some View {
            let isSelected = scope == value
            return Button {
                scope = isSelected && value != .all ? .all : value
            } label: {
                HStack(spacing: 4) {
                    if let systemImage {
                        Image(systemName: systemImage)
                    }
                    Text(title)
                        .lineLimit(1)
                }
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        @ViewBuilder private func folderActions(_ name: String) -> some View {
            Button {
                renamedFolderName = name
                renamingFolder = name
            } label: {
                Label(String(localized: "Rename", comment: "Meal library rename folder button"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                MealFolderStore().deleteFolder(name)
                if scope == .folder(name) {
                    scope = .all
                }
                reloadFolders()
            } label: {
                Label(String(localized: "Delete folder", comment: "FoodFinder delete saved-meal folder"), systemImage: "trash")
            }
        }

        private var filterChips: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        let query = filter.nameQuery
                        filter = GalleryFilter()
                        filter.nameQuery = query
                    } label: {
                        Label(
                            String(localized: "Clear filters", comment: "Clear meal gallery filters"),
                            systemImage: "xmark.circle.fill"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    if let slot = filter.mealSlot {
                        chip(slot.localizedTitle)
                    }
                    if filter.startDate != nil || filter.endDate != nil {
                        chip(String(localized: "Date", comment: "Meal library date filter chip"))
                    }
                    if filter.minCarbs != nil || filter.maxCarbs != nil {
                        chip(carbChipTitle)
                    }
                    ForEach(Array(filter.tags).sorted(), id: \.self) { tag in
                        chip(tag)
                    }
                }
            }
        }

        private var carbChipTitle: String {
            switch (filter.minCarbs, filter.maxCarbs) {
            case let (min?, max?):
                return "\(Int(min))–\(Int(max)) g"
            case let (min?, nil):
                return "≥ \(Int(min)) g"
            case let (nil, max?):
                return "≤ \(Int(max)) g"
            default:
                return String(localized: "Carbs", comment: "Meal gallery carbs filter chip")
            }
        }

        private func chip(_ title: String) -> some View {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
        }

        // MARK: - Sections

        /// One row that scrolls sideways; expanded, up to three rows.
        private func savedSection(_ meals: [DisplayMeal]) -> some View {
            let canExpand = meals.count > Self.savedMaxRows
            let rows = savedExpanded && canExpand ? min(Self.savedMaxRows, meals.count) : 1
            return VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(localized: "Saved Meals", comment: "Saved meal presets section header"))
                        .font(.headline)
                    Text("\(meals.count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if canExpand {
                        Button {
                            savedExpanded.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(savedExpanded
                                    ? String(localized: "Less", comment: "Collapse the saved meals")
                                    : String(localized: "More", comment: "Expand the saved meals"))
                                Image(systemName: "chevron.down")
                                    .rotationEffect(.degrees(savedExpanded ? 180 : 0))
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityLabel(savedExpanded
                            ? String(localized: "Show one row of saved meals", comment: "Collapse saved meals, spoken")
                            : String(localized: "Show more saved meals", comment: "Expand saved meals, spoken"))
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(
                        rows: Array(repeating: GridItem(.fixed(Self.savedRowHeight), spacing: 12, alignment: .top), count: rows),
                        alignment: .top,
                        spacing: 12
                    ) {
                        ForEach(meals) { meal in
                            mealTile(meal)
                                .frame(width: Self.savedTileWidth, height: Self.savedRowHeight, alignment: .top)
                        }
                    }
                }
                .frame(height: CGFloat(rows) * Self.savedRowHeight + CGFloat(rows - 1) * 12)
            }
        }

        @ViewBuilder private func mealsSection(_ meals: [DisplayMeal]) -> some View {
            if meals.isEmpty {
                if !isLoading {
                    noMatchingMeals
                }
            } else {
                FoodFinderMealGridSection(
                    title: isSearching || hasSheetFilters || scope != .all
                        ? String(localized: "Results", comment: "Meal library filtered meals header")
                        : String(localized: "All meals", comment: "Meal library history section header"),
                    count: meals.count
                ) {
                    ForEach(meals) { meal in
                        mealTile(meal, showsDate: !meal.isUndated)
                    }
                }
            }
        }

        private var noMatchingMeals: some View {
            ContentUnavailableView(
                String(localized: "No matching meals", comment: "Meal gallery empty filter title"),
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text(String(
                    localized: "Try another search, folder or filter.",
                    comment: "Meal library empty filter description"
                ))
            )
            .frame(maxWidth: .infinity)
        }

        private func mealTile(_ meal: DisplayMeal, showsDate: Bool = false) -> some View {
            let isSaved = meal.savedID != nil || savedMemberKeys.contains(meal.memberKey)
            let recent = fallbackResults.first { $0.id == meal.id }
            return Button {
                searchFocus.wrappedValue = false
                selectedMeal = meal
            } label: {
                FoodFinderMealTile(
                    title: meal.title,
                    carbs: meal.totalCarbs,
                    subtitle: showsDate ? meal.date.formatted(date: .abbreviated, time: .shortened) : nil,
                    photoID: meal.isUndated ? nil : meal.id,
                    inlineImage: meal.fullImageData,
                    badgeSystemImage: isSaved && meal.savedID == nil ? "bookmark.fill" : nil
                )
            }
            .buttonStyle(.plain)
            .contextMenu {
                folderMenu(for: meal)
                if isSaved, let savedID = savedEntryID(for: meal), let onRemoveSavedMeal {
                    Button(role: .destructive) {
                        onRemoveSavedMeal(savedID)
                    } label: {
                        Label(
                            String(localized: "Remove from saved meals", comment: "Remove a meal from the FoodFinder saved meals"),
                            systemImage: "bookmark.slash"
                        )
                    }
                } else if !isSaved, let onSaveMeal {
                    Button {
                        onSaveMeal(preferredResult(for: meal))
                    } label: {
                        Label(String(localized: "Save", comment: "Save as meal preset"), systemImage: "bookmark")
                    }
                }
                if meal.savedID == nil, let recent, let onDeleteRecent {
                    Button(role: .destructive) {
                        onDeleteRecent(recent)
                    } label: {
                        Label(String(localized: "Delete", comment: "Delete recent meal"), systemImage: "trash")
                    }
                }
            }
        }

        @ViewBuilder private func folderMenu(for meal: DisplayMeal) -> some View {
            Menu {
                ForEach(folderNames, id: \.self) { name in
                    Button {
                        MealFolderStore().toggle(name, forMemberKey: meal.memberKey)
                        reloadFolders()
                    } label: {
                        if isInFolder(meal, name) {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
                Button {
                    startNewFolder(for: meal.memberKey)
                } label: {
                    Label(
                        String(localized: "New folder…", comment: "FoodFinder new saved-meal folder from a meal"),
                        systemImage: "folder.badge.plus"
                    )
                }
            } label: {
                Label(String(localized: "Folders", comment: "Meal library browse-by-folder mode"), systemImage: "folder")
            }
        }

        // MARK: - Folders

        private func startNewFolder(for memberKey: String?) {
            newFolderMemberKey = memberKey
            newFolderName = ""
            isAddingFolder = true
        }

        private func addFolder() {
            let store = MealFolderStore()
            if let name = store.addFolder(newFolderName), let key = newFolderMemberKey, !store.isInFolder(name, memberKey: key) {
                store.toggle(name, forMemberKey: key)
            }
            newFolderMemberKey = nil
            newFolderName = ""
            reloadFolders()
        }

        private func reloadFolders() {
            let store = MealFolderStore()
            folderNames = store.folderNames()
            folderAssignments = store.assignments()
            filter.tags = filter.tags.filter { tag in folderNames.contains { SavedMealFolderStore.same($0, tag) } }
            if case let .folder(name) = scope, !folderNames.contains(where: { SavedMealFolderStore.same($0, name) }) {
                scope = .all
            }
        }

        // MARK: - Loading

        private func loadMeals() async {
            let fallback = fallbackResults
            // Do disk reads off the main actor, then publish on the main actor.
            let loaded: ([DisplayMeal], [String], [String: [String]]) = await Task.detached(priority: .userInitiated) {
                let store = MealGalleryStore.shared
                let index = store.loadIndex()
                let folderStore = MealFolderStore()
                folderStore.migrateIfNeeded(galleryItems: index, galleryGroupNames: store.loadGroupNames())
                let meals = index.aiInsightsUniqued(by: \.id).map { item in
                    Self.makeDisplayMeal(item: item, fallback: fallback.first(where: { $0.id == item.id }))
                }
                return (meals, folderStore.folderNames(), folderStore.assignments())
            }.value

            await MainActor.run {
                self.archivedMeals = loaded.0
                self.folderNames = loaded.1
                self.folderAssignments = loaded.2
                self.isLoading = false
            }
        }

        nonisolated private static func makeDisplayMeal(
            item: MealGalleryStore.GalleryItem,
            fallback: FoodAnalysisResult?
        ) -> DisplayMeal {
            let snapshots = item.items.isEmpty
                ? (fallback?.items.map { GalleryFoodSnapshot(item: $0) } ?? [])
                : item.items
            let itemCarbs: [DisplayMeal.ItemCarb]
            if let fallback, !fallback.items.isEmpty {
                itemCarbs = fallback.items.map { .init(id: $0.id, name: $0.name, carbs: $0.adjustedCarbs) }
            } else {
                itemCarbs = snapshots.map {
                    .init(id: UUID(), name: $0.name, carbs: $0.carbs * $0.portionMultiplier)
                }
            }
            let isDrink = fallback.map { DrinkClassifier.isDrink($0.items) } ?? DrinkClassifier.isDrink(snapshots)
            return DisplayMeal(
                id: item.id,
                date: item.date,
                mealName: item.mealName ?? fallback?.mealName,
                totalCarbs: item.totalCarbs,
                totalFat: item.totalFat > 0 ? item.totalFat : (fallback?.totalFat ?? 0),
                totalProtein: item.totalProtein > 0 ? item.totalProtein : (fallback?.totalProtein ?? 0),
                totalFiber: item.totalFiber,
                totalCalories: item.totalCalories,
                mealSlot: item.resolvedMealSlot(),
                memberKey: MealFolderStore.memberKey(for: item),
                fullImageData: fallback?.imageData,
                items: itemCarbs,
                snapshots: snapshots,
                isDrink: isDrink
            )
        }

        nonisolated private static func makeDisplayMeal(result: FoodAnalysisResult) -> DisplayMeal {
            DisplayMeal(
                id: result.id,
                date: result.timestamp,
                mealName: result.mealName?.aiInsightsNilIfEmpty ?? result.mealDescription,
                totalCarbs: result.totalCarbs,
                totalFat: result.totalFat,
                totalProtein: result.totalProtein,
                totalFiber: result.totalFiber,
                totalCalories: result.totalCalories,
                mealSlot: MealSlot.from(date: result.timestamp),
                memberKey: MealFolderStore.memberKey(for: result),
                fullImageData: result.imageData,
                items: result.items.map { .init(id: $0.id, name: $0.name, carbs: $0.adjustedCarbs) },
                snapshots: result.items.map { GalleryFoodSnapshot(item: $0) },
                isDrink: DrinkClassifier.isDrink(result.items)
            )
        }

        /// Project a display row back onto `GalleryItem` so the shared filter matcher stays the single source of
        /// truth. Its tags are the meal's folders, so the folder filter and the search see them.
        private func displayMealAsItem(_ meal: DisplayMeal) -> MealGalleryStore.GalleryItem {
            MealGalleryStore.GalleryItem(
                id: meal.id,
                date: meal.date,
                mealName: meal.title,
                totalCarbs: meal.totalCarbs,
                thumbnailFilename: "\(meal.id.uuidString).jpg",
                totalFat: meal.totalFat,
                totalProtein: meal.totalProtein,
                totalFiber: meal.totalFiber,
                totalCalories: meal.totalCalories,
                tags: folders(of: meal),
                mealSlot: meal.mealSlot,
                items: meal.snapshots
            )
        }

        func preferredResult(for meal: DisplayMeal) -> FoodAnalysisResult {
            if let savedID = meal.savedID, let saved = savedMeals.first(where: { $0.id == savedID }) {
                return saved.result
            }
            if let fallback = fallbackResults.first(where: { $0.id == meal.id }), !fallback.items.isEmpty {
                return fallback
            }
            return meal.resolvedResult
        }
    }

    // MARK: - Detail

    /// Full-size view of a single gallery meal. The photo is full-bleed; the title sits under it.
    struct MealDetailView: View {
        let meal: MealLibrarySection.DisplayMeal
        let result: FoodAnalysisResult
        var knownFolders: [String] = []
        var shareEnabled: Bool = false
        var units: GlucoseUnits = .mgdL
        var onOpenInFoodFinder: ((FoodAnalysisResult) -> Void)? = nil
        var onUseInBolusCalculator: ((FoodAnalysisResult) -> Void)? = nil
        var onFoldersChanged: (([String]) -> Void)? = nil

        @Environment(\.dismiss) private var dismiss
        @Environment(\.colorScheme) private var colorScheme
        @State private var folders: [String]
        @State private var newFolder: String = ""
        /// Portion the user is about to dose. Starts as the saved meal and scales with the same
        /// whole-meal math as FoodFinder (`FoodAnalysisResult.scaledToMealPortion`). Not written
        /// back to the library: the saved meal stays what was recorded.
        @State private var workingResult: FoodAnalysisResult
        /// True while the bolus button's portion slider is unfolded; the multiplier badge steps aside.
        @State private var bolusSliderActive = false
        /// HD photo from the gallery store, for meals whose capture has left the recent list.
        @State private var photoData: Data?
        @State private var showStickyTitle = false
        @State private var showPhoto = false
        @State private var editingItem: FoodItem?
        /// The ingredient whose portion track is open, so its row can draw above the rows around it.
        @State private var activeDragItemID: UUID?

        private var displayImageData: Data? {
            result.imageData ?? photoData ?? meal.fullImageData
        }

        init(
            meal: MealLibrarySection.DisplayMeal,
            result: FoodAnalysisResult,
            folders: [String] = [],
            knownFolders: [String] = [],
            shareEnabled: Bool = false,
            units: GlucoseUnits = .mgdL,
            onOpenInFoodFinder: ((FoodAnalysisResult) -> Void)? = nil,
            onUseInBolusCalculator: ((FoodAnalysisResult) -> Void)? = nil,
            onFoldersChanged: (([String]) -> Void)? = nil
        ) {
            self.meal = meal
            self.result = result
            self.knownFolders = knownFolders
            self.shareEnabled = shareEnabled
            self.units = units
            self.onOpenInFoodFinder = onOpenInFoodFinder
            self.onUseInBolusCalculator = onUseInBolusCalculator
            self.onFoldersChanged = onFoldersChanged
            _folders = State(initialValue: folders)
            _workingResult = State(initialValue: result)
        }

        /// Date and meal slot; a meal preset has no meal time.
        private var subtitleText: String? {
            guard !meal.isUndated else { return nil }
            return String(
                format: String(localized: "%1$@ at %2$@ · %3$@", comment: "Meal detail date, time, and slot"),
                dateOnlyText,
                timeOnlyText,
                meal.mealSlot.localizedTitle
            )
        }

        private var dateOnlyText: String {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
            return formatter.string(from: meal.date)
        }

        private var timeOnlyText: String {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.timeStyle = .short
            formatter.dateStyle = .none
            return formatter.string(from: meal.date)
        }

        private var cardFill: Color {
            colorScheme == .dark ? Color.bgDarkerDarkBlue.opacity(0.8) : Color.white
        }

        private var shareContent: MealShareContent {
            MealShareContent(
                title: meal.title,
                subtitle: subtitleText,
                carbs: workingResult.totalCarbs,
                fat: workingResult.totalFat,
                protein: workingResult.totalProtein,
                fiber: workingResult.totalFiber,
                calories: workingResult.totalCalories,
                photo: displayImageData
            )
        }

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // Above the cards below it, so the portion track can unfold past the photo edge.
                        hero
                            .zIndex(1)
                        VStack(alignment: .leading, spacing: 16) {
                            titleBlock
                            if !workingResult.items.isEmpty {
                                itemsCard
                                    .zIndex(activeDragItemID == nil ? 0 : 2)
                            }
                            responseCard
                            foldersCard
                            companionAction
                        }
                        .padding(16)
                    }
                }
                .coordinateSpace(name: "mealDetail")
                .onPreferenceChange(MealTitleMinYKey.self) { minY in
                    let next = minY < 8
                    if next != showStickyTitle {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showStickyTitle = next
                        }
                    }
                }
                .background(colorScheme == .dark ? Color.clear : Color(UIColor.systemGroupedBackground))
                .task {
                    guard result.imageData == nil, meal.fullImageData == nil, !meal.isUndated else { return }
                    let id = meal.id
                    photoData = await Task.detached(priority: .userInitiated) {
                        let store = MealGalleryStore.shared
                        return store.photoData(forMealID: id) ?? store.thumbnailData(forMealID: id)
                    }.value
                }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        MealShareButton(content: shareContent)
                    }
                    ToolbarItem(placement: .principal) {
                        Text(showStickyTitle ? meal.title : String(localized: "Meal", comment: "Meal detail navigation title"))
                            .font(.headline)
                            .lineLimit(1)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            dismiss()
                        } label: {
                            Text(String(localized: "Done", comment: "Close meal detail button"))
                        }
                    }
                }
                .fullScreenCover(isPresented: $showPhoto) {
                    if let image = heroImage {
                        MealPhotoViewer(image: image, title: meal.title, subtitle: subtitleText)
                    }
                }
                .sheet(item: $editingItem) { item in
                    GramAmountEditor(name: item.name, text: PortionDragTrack.label(item.adjustedCarbs)) { newValue in
                        setAdjustedCarbs(newValue, for: item.id)
                    }
                }
            }
        }

        private var heroImage: UIImage? {
            displayImageData.flatMap { UIImage(data: $0) }
        }

        private var hero: some View {
            ZStack(alignment: .bottom) {
                if let image = heroImage {
                    MealFilledPhoto(image: image)
                        .frame(maxWidth: .infinity)
                        .frame(height: 460)
                        .contentShape(Rectangle())
                        .onTapGesture { showPhoto = true }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(String(localized: "Meal photo", comment: "Open the full-screen meal photo"))
                } else {
                    Color(UIColor.secondarySystemBackground)
                        .frame(height: 220)
                }
                LinearGradient(
                    colors: [.clear, .black.opacity(0.15), .black.opacity(0.62)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 200)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
                MealMacroOverlay(
                    carbs: workingResult.totalCarbs,
                    fat: workingResult.totalFat,
                    protein: workingResult.totalProtein,
                    fiber: workingResult.totalFiber,
                    calories: workingResult.totalCalories
                ) {
                    heroButtons
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity)
        }

        private var heroButtons: some View {
            HStack(alignment: .bottom, spacing: 10) {
                if onOpenInFoodFinder != nil {
                    Button {
                        onOpenInFoodFinder?(workingResult)
                        dismiss()
                    } label: {
                        MealGlassIconButton(
                            systemImage: "fork.knife",
                            accessibilityLabel: String(localized: "Open in FoodFinder", comment: "Reload gallery meal into FoodFinder")
                        )
                    }
                    .buttonStyle(.plain)
                }
                if onUseInBolusCalculator != nil {
                    PortionDragControl(
                        multiplier: workingResult.appliedMealPortionMultiplier,
                        onTap: {
                            onUseInBolusCalculator?(workingResult)
                            dismiss()
                        },
                        onChange: { newValue in
                            workingResult = workingResult.scaledToMealPortion(newValue)
                        },
                        onActiveChange: { active in
                            bolusSliderActive = active
                        }
                    ) {
                        MealGlassIconButton(
                            systemImage: "syringe.fill",
                            filled: true,
                            accessibilityLabel: String(
                                localized: "Use in Bolus Calculator. Hold and drag up or down to change the portion.",
                                comment: "Meal detail bolus button. Does not deliver insulin."
                            )
                        )
                        .overlay(alignment: .topTrailing) {
                            // Always visible, so it is clear the button has a portion multiplier you can hold.
                            Text("×" + PortionDragTrack.label(workingResult.appliedMealPortionMultiplier))
                                .font(.system(size: 11, weight: .bold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(.black)
                                .frame(minWidth: 26)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.white))
                                .fixedSize()
                                .offset(x: 6, y: -6)
                                .scaleEffect(bolusSliderActive ? 0.2 : 1, anchor: .center)
                                .opacity(bolusSliderActive ? 0 : 1)
                                .animation(.spring(response: 0.28, dampingFraction: 0.72), value: bolusSliderActive)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .disabled(
                        workingResult.totalCarbs == 0
                            && workingResult.totalFat == 0
                            && workingResult.totalProtein == 0
                            && workingResult.items.isEmpty
                    )
                }
            }
        }

        private var titleBlock: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                if let subtitleText {
                    Text(subtitleText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: MealTitleMinYKey.self,
                        value: geo.frame(in: .named("mealDetail")).minY
                    )
                }
            }
        }

        private var itemsCard: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Ingredients", comment: "FoodFinder ingredients section"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(workingResult.items) { item in
                    HStack {
                        Text(item.name)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        PortionDragControl(
                            multiplier: max(0.1, item.portionMultiplier),
                            range: 0.1 ... 10,
                            onTap: { editingItem = item },
                            onChange: { newValue in
                                setIngredientMultiplier(newValue, for: item.id)
                            },
                            onActiveChange: { active in
                                if active {
                                    activeDragItemID = item.id
                                } else if activeDragItemID == item.id {
                                    activeDragItemID = nil
                                }
                            },
                            trackOnPhoto: false
                        ) {
                            Text("\(PortionDragTrack.label(item.adjustedCarbs)) g")
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(.blue)
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                    .font(.subheadline)
                    .padding(.vertical, 4)
                    .zIndex(activeDragItemID == item.id ? 1 : 0)
                    if item.id != workingResult.items.last?.id {
                        Divider()
                    }
                }
                Label(
                    String(localized: "AI estimates may be inaccurate. Always verify carb counts before dosing.", comment: "FoodFinder disclaimer"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.top, 4)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(cardFill))
        }

        private func setIngredientMultiplier(_ multiplier: Double, for id: UUID) {
            guard let index = workingResult.items.firstIndex(where: { $0.id == id }) else { return }
            workingResult.items[index].portionMultiplier = max(0.1, multiplier)
        }

        private func setAdjustedCarbs(_ carbs: Double, for id: UUID) {
            guard let index = workingResult.items.firstIndex(where: { $0.id == id }) else { return }
            let multiplier = max(0.01, workingResult.items[index].portionMultiplier)
            workingResult.items[index].carbs = max(0, carbs) / multiplier
        }

        private var responseCard: some View {
            let keys = MealResponseKeys(results: [result])
            return MealResponseCard(
                title: String(localized: "Glucose after this meal", comment: "Meal detail response card title"),
                mealIDs: keys.mealIDs,
                foodResultIDs: keys.foodResultIDs,
                units: units,
                cardFill: cardFill,
                currentCarbs: workingResult.totalCarbs
            )
        }

        private var foldersCard: some View {
            foldersSection
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(cardFill))
        }

        /// Share stays in the toolbar. Companion publishing stays on the page, under the folders.
        @ViewBuilder private var companionAction: some View {
            if shareEnabled, let source = displayImageData {
                Button {
                    let payload = SharedMealPayload(result: workingResult, thumbnailFilename: nil)
                    Task.detached(priority: .userInitiated) {
                        let photo = MealGalleryStore.makePhotoJPEG(from: source) ?? source
                        MealCompanionPublisher.shared.publish(payload: payload, thumbnailJPEG: photo)
                    }
                } label: {
                    Text(String(localized: "Send to companion", comment: "Manually publish one gallery meal to companion outbox"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }

        private var foldersSection: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Folders", comment: "Meal library browse-by-folder mode"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                if !folders.isEmpty {
                    FlowTagList(tags: folders) { folder in
                        folders.removeAll { $0 == folder }
                        onFoldersChanged?(folders)
                    }
                }

                HStack {
                    TextField(
                        String(localized: "Add folder", comment: "Add a meal to a new library folder"),
                        text: $newFolder
                    )
                    Button(String(localized: "Add", comment: "Add meal gallery group")) {
                        addFolder(newFolder)
                    }
                    .disabled(newFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !knownFolders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(knownFolders, id: \.self) { name in
                                Button(name) {
                                    addFolder(name)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)
                                .disabled(folders.contains { SavedMealFolderStore.same($0, name) })
                            }
                        }
                    }
                }
            }
        }

        private func addFolder(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            newFolder = ""
            guard !trimmed.isEmpty, !folders.contains(where: { SavedMealFolderStore.same($0, trimmed) }) else { return }
            folders.append(knownFolders.first { SavedMealFolderStore.same($0, trimmed) } ?? trimmed)
            onFoldersChanged?(folders)
        }
    }

    // MARK: - Filters

    struct GalleryFilterSheet: View {
        @Binding var filter: GalleryFilter
        var knownTags: [String]
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    Section(String(localized: "Date", comment: "Meal gallery date filter section")) {
                        Toggle(
                            String(localized: "Limit start date", comment: "Enable meal gallery start-date filter"),
                            isOn: Binding(
                                get: { filter.startDate != nil },
                                set: { filter.startDate = $0 ? Calendar.current.startOfDay(for: Date()) : nil }
                            )
                        )
                        Toggle(
                            String(localized: "Limit end date", comment: "Enable meal gallery end-date filter"),
                            isOn: Binding(
                                get: { filter.endDate != nil },
                                set: { filter.endDate = $0 ? Date() : nil }
                            )
                        )
                        if filter.startDate != nil {
                            DatePicker(
                                String(localized: "From", comment: "Meal gallery date-from"),
                                selection: Binding(
                                    get: { filter.startDate ?? Date() },
                                    set: { filter.startDate = $0 }
                                ),
                                displayedComponents: .date
                            )
                        }
                        if filter.endDate != nil {
                            DatePicker(
                                String(localized: "To", comment: "Meal gallery date-to"),
                                selection: Binding(
                                    get: { filter.endDate ?? Date() },
                                    set: { filter.endDate = $0 }
                                ),
                                displayedComponents: .date
                            )
                        }
                        HStack {
                            presetButton(String(localized: "Today", comment: "Meal gallery today preset")) {
                                let start = Calendar.current.startOfDay(for: Date())
                                filter.startDate = start
                                filter.endDate = Date()
                            }
                            presetButton(String(localized: "7 days", comment: "Meal gallery last-7-days preset")) {
                                filter.startDate = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date()))
                                filter.endDate = Date()
                            }
                            presetButton(String(localized: "30 days", comment: "Meal gallery last-30-days preset")) {
                                filter.startDate = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date()))
                                filter.endDate = Date()
                            }
                        }
                    }

                    Section(String(localized: "Carbs", comment: "Meal gallery carbs filter section")) {
                        Toggle(
                            String(localized: "Minimum carbs", comment: "Enable meal gallery min-carbs filter"),
                            isOn: Binding(
                                get: { filter.minCarbs != nil },
                                set: { filter.minCarbs = $0 ? 0 : nil }
                            )
                        )
                        if filter.minCarbs != nil {
                            Stepper(
                                String(localized: "At least \(Int(filter.minCarbs ?? 0)) g", comment: "Meal gallery min carbs stepper"),
                                value: Binding(
                                    get: { filter.minCarbs ?? 0 },
                                    set: { filter.minCarbs = $0 }
                                ),
                                in: 0 ... 300,
                                step: 5
                            )
                        }
                        Toggle(
                            String(localized: "Maximum carbs", comment: "Enable meal gallery max-carbs filter"),
                            isOn: Binding(
                                get: { filter.maxCarbs != nil },
                                set: { filter.maxCarbs = $0 ? 60 : nil }
                            )
                        )
                        if filter.maxCarbs != nil {
                            Stepper(
                                String(localized: "At most \(Int(filter.maxCarbs ?? 0)) g", comment: "Meal gallery max carbs stepper"),
                                value: Binding(
                                    get: { filter.maxCarbs ?? 0 },
                                    set: { filter.maxCarbs = $0 }
                                ),
                                in: 0 ... 300,
                                step: 5
                            )
                        }
                    }

                    Section(String(localized: "Meal", comment: "Meal gallery slot filter section")) {
                        Picker(
                            String(localized: "Meal slot", comment: "Meal gallery slot filter picker"),
                            selection: Binding(
                                get: { filter.mealSlot },
                                set: { filter.mealSlot = $0 }
                            )
                        ) {
                            Text(String(localized: "Any", comment: "Any meal slot")).tag(Optional<MealSlot>.none)
                            ForEach(MealSlot.allCases) { slot in
                                Text(slot.localizedTitle).tag(Optional(slot))
                            }
                        }
                    }

                    if !knownTags.isEmpty {
                        Section(String(localized: "Folders", comment: "Meal library browse-by-folder mode")) {
                            ForEach(knownTags, id: \.self) { tag in
                                Toggle(tag, isOn: Binding(
                                    get: { filter.tags.contains(tag) },
                                    set: { on in
                                        if on { filter.tags.insert(tag) }
                                        else { filter.tags.remove(tag) }
                                    }
                                ))
                            }
                        }
                    }
                }
                .navigationTitle(String(localized: "Filters", comment: "Meal gallery filters title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(String(localized: "Clear", comment: "Clear meal gallery filters")) {
                            filter = GalleryFilter()
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "Done", comment: "Close meal gallery filters")) {
                            dismiss()
                        }
                    }
                }
            }
        }

        private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .font(.caption)
        }
    }

    struct CompanionShareSettingsSheet: View {
        @Binding var isEnabled: Bool
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    CompanionShareSettingsForm(isEnabled: $isEnabled)
                }
                .navigationTitle(String(localized: "Companion sharing", comment: "Companion share settings title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "Done", comment: "Close companion share settings")) {
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    /// Toggle + companion invite link. User-visible copy never includes `<TEAM>`.
    struct CompanionShareSettingsForm: View {
        @Binding var isEnabled: Bool
        var usesChartRowBackground: Bool = false

        @State private var shareURLString: String = MealCompanionPublisher.shared.storedShareURLString() ?? ""
        @State private var ownerName: String = MealCompanionShareSettings.storedOwnerDisplayName()
        @State private var isRefreshingInvite = false
        @State private var inviteStatus: String?
        @State private var inviteStatusIsError = false

        private var containerID: String {
            MealCompanionShareSettings.displayContainerIdentifier()
        }

        private var inviteURL: URL? {
            MealCompanionShareSettings.validatedICloudShareURL(from: shareURLString)
        }

        var body: some View {
            Section {
                Toggle(isOn: $isEnabled) {
                    Text(String(localized: "Share meals with companion", comment: "Opt-in companion meal share toggle"))
                }
                .onChange(of: isEnabled) { _, newValue in
                    MealCompanionPublisher.shared.isShareEnabled = newValue
                    reloadStoredURL()
                    if newValue { refreshEntitlementStatus() }
                }

                if isEnabled {
                    TextField(
                        String(localized: "Name on shared meals", comment: "Companion owner display name field"),
                        text: $ownerName,
                        prompt: Text(MealCompanionShareSettings.defaultOwnerDisplayName)
                    )
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .onChange(of: ownerName) { _, newValue in
                        MealCompanionShareSettings.setOwnerDisplayName(newValue)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "CloudKit container", comment: "Companion CloudKit container label"))
                            .font(.subheadline)
                        Text(containerID)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }

                    if let inviteURL {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(String(localized: "Invite link", comment: "Companion invite URL label"))
                                .font(.subheadline)
                            Text(inviteURL.absoluteString)
                                .font(.caption)
                                .textSelection(.enabled)
                                .foregroundStyle(.secondary)
                            Button(String(localized: "Copy invite link", comment: "Copy companion invite URL")) {
                                copyInviteLink()
                            }
                            .disabled(isRefreshingInvite)
                        }
                    } else {
                        Text(String(
                            localized: "The invite link appears after CloudKit creates a share — tap Create invite, or it shows up after the first published meal.",
                            comment: "Companion invite missing help"
                        ))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }

                    Button {
                        Task { await refreshInvite() }
                    } label: {
                        if isRefreshingInvite {
                            ProgressView()
                        } else {
                            Text(String(localized: "Create / refresh invite", comment: "Create or refresh companion CKShare URL"))
                        }
                    }
                    .disabled(isRefreshingInvite)

                    if let inviteStatus {
                        Text(inviteStatus)
                            .font(.footnote)
                            .foregroundStyle(inviteStatusIsError ? Color.red : Color.secondary)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text(String(localized: "Companion sharing", comment: "Companion meal share settings header"))
            } footer: {
                Text(String(
                    localized: "Off by default. When on, newly archived meals share name, time, and photo only — never glucose, IOB, COB, or Nightscout. Copy the invite link for the companion app. This is not the Trio therapy App Group.",
                    comment: "Companion meal share privacy footer without TEAM placeholder"
                ))
            }
            .modifier(OptionalChartRowBackground(enabled: usesChartRowBackground))
            .onAppear {
                reloadStoredURL()
                ownerName = MealCompanionShareSettings.storedOwnerDisplayName()
                if isEnabled { refreshEntitlementStatus() }
            }
        }

        private func reloadStoredURL() {
            shareURLString = MealCompanionPublisher.shared.storedShareURLString() ?? ""
        }

        private func refreshEntitlementStatus() {
            let id = MealCompanionShareSettings.cloudKitContainerIdentifier()
            switch MealCloudKitEntitlement.check(id) {
            case .entitled:
                return
            case .missing:
                setInviteStatus(MealCompanionShareError.missingCloudKitEntitlement.localizedDescription, isError: true)
            case .unreadable:
                setInviteStatus(MealCompanionShareError.unreadableSigningEntitlements.localizedDescription, isError: true)
            }
        }

        private func setInviteStatus(_ text: String?, isError: Bool) {
            inviteStatus = text
            inviteStatusIsError = isError
        }

        /// Pasteboard-only copy on the next main-queue turn. Do not flip button
        /// identity (`didCopy` / `ShareLink` / bordered `HStack`) during the tap —
        /// that rebuild crashed SwiftUI on device.
        @MainActor
        private func copyInviteLink() {
            guard let url = MealCompanionShareSettings.validatedICloudShareURL(from: shareURLString) else {
                setInviteStatus(
                    String(
                        localized: "No valid invite link to copy. Tap Create / refresh invite.",
                        comment: "Companion invite copy missing or invalid URL"
                    ),
                    isError: true
                )
                return
            }
            let text = url.absoluteString
            guard !text.isEmpty else {
                setInviteStatus(
                    String(
                        localized: "No valid invite link to copy. Tap Create / refresh invite.",
                        comment: "Companion invite copy missing or invalid URL"
                    ),
                    isError: true
                )
                return
            }
            DispatchQueue.main.async {
                writeInviteToPasteboard(text)
            }
        }

        @MainActor
        private func writeInviteToPasteboard(_ text: String) {
            guard MealCompanionShareSettings.validatedICloudShareURL(from: text) != nil else {
                setInviteStatus(
                    String(
                        localized: "No valid invite link to copy. Tap Create / refresh invite.",
                        comment: "Companion invite copy missing or invalid URL"
                    ),
                    isError: true
                )
                return
            }
            UIPasteboard.general.string = text
            setInviteStatus(
                String(
                    localized: "Copied. Send this invite link to your companion.",
                    comment: "Companion invite copied confirmation"
                ),
                isError: false
            )
        }

        @MainActor
        private func refreshInvite() async {
            isRefreshingInvite = true
            setInviteStatus(nil, isError: false)
            defer { isRefreshingInvite = false }
            let result = await MealCompanionPublisher.shared.ensureInviteShare()
            switch result {
            case let .success(url):
                if let validated = MealCompanionShareSettings.validatedICloudShareURL(from: url) {
                    shareURLString = validated.absoluteString
                    setInviteStatus(
                        String(
                            localized: "Invite ready. Copy the link for your companion.",
                            comment: "Companion invite created"
                        ),
                        isError: false
                    )
                } else {
                    reloadStoredURL()
                    let shown = url.count > 120 ? String(url.prefix(117)) + "..." : url
                    setInviteStatus(
                        MealCompanionShareError.inviteCreateFailed(
                            "CloudKit returned \"\(shown)\" which is not an https iCloud share link."
                        ).localizedDescription,
                        isError: true
                    )
                }
            case let .failure(error):
                reloadStoredURL()
                setInviteStatus(MealCompanionShareError.userFacingMessage(for: error), isError: true)
            }
        }
    }

    private struct OptionalChartRowBackground: ViewModifier {
        let enabled: Bool

        func body(content: Content) -> some View {
            if enabled {
                content.listRowBackground(Color.chart)
            } else {
                content
            }
        }
    }

    private struct FlowTagList: View {
        let tags: [String]
        var onRemove: (String) -> Void

        var body: some View {
            FlexibleTagWrap(tags: tags, onRemove: onRemove)
        }
    }

    private struct FlexibleTagWrap: View {
        let tags: [String]
        var onRemove: (String) -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text(tag)
                            .font(.caption)
                        Button {
                            onRemove(tag)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
            }
        }
    }
}

// MARK: - Share card

extension AIInsights {
    /// What the share image of a meal shows. Never glucose, insulin or any therapy data.
    struct MealShareContent: Equatable {
        var title: String
        var subtitle: String?
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        /// Meal photo; a meal without one gets the FoodFinder placeholder.
        var photo: Data?
        /// Meal whose archived photo is used when `photo` is nil.
        var photoMealID: UUID?

        init(
            title: String,
            subtitle: String?,
            carbs: Double,
            fat: Double,
            protein: Double,
            fiber: Double,
            calories: Double,
            photo: Data?,
            photoMealID: UUID? = nil
        ) {
            self.title = title
            self.subtitle = subtitle
            self.carbs = carbs
            self.fat = fat
            self.protein = protein
            self.fiber = fiber
            self.calories = calories
            self.photo = photo
            self.photoMealID = photoMealID
        }

        init(result: FoodAnalysisResult, title: String, subtitle: String?, photo: Data?) {
            self.init(
                title: title,
                subtitle: subtitle,
                carbs: result.totalCarbs,
                fat: result.totalFat,
                protein: result.totalProtein,
                fiber: result.totalFiber,
                calories: result.totalCalories,
                photo: photo,
                photoMealID: result.id
            )
        }

        /// Renders the share card. The photo is downscaled off the main thread first.
        @MainActor func render() async -> UIImage? {
            let data = photo
            let mealID = photoMealID
            let photo: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let source = data ?? mealID.flatMap({ MealGalleryStore.shared.photoData(forMealID: $0) }),
                      let jpeg = MealGalleryStore.makePhotoJPEG(from: source)
                else { return nil }
                return UIImage(data: jpeg)
            }.value
            let renderer = ImageRenderer(content: MealShareCard(content: self, photo: photo))
            renderer.scale = 3
            renderer.isOpaque = true
            return renderer.uiImage
        }
    }

    /// The image a meal is shared as: the photo with the meal name on it, the macros underneath, in the look of the
    /// FoodFinder meal card. Always light, so it reads the same wherever it is sent.
    struct MealShareCard: View {
        let content: MealShareContent
        let photo: UIImage?

        static let width: CGFloat = 390
        private static let photoHeight: CGFloat = 300

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    photoView
                        .frame(width: Self.width - 24, height: Self.photoHeight)
                        .clipped()

                    VStack(alignment: .leading, spacing: 4) {
                        Text(content.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = content.subtitle {
                            Text(subtitle)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 36)
                    .padding(.bottom, 14)
                    .frame(width: Self.width - 24, alignment: .leading)
                    .background(
                        LinearGradient(
                            colors: [.black.opacity(0), .black.opacity(0.68)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.0f", content.carbs))
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .foregroundStyle(.blue)
                        Text(String(localized: "g carbs", comment: "FoodFinder carbs hero unit"))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }

                    let chips = macroChips
                    if !chips.isEmpty {
                        HStack(spacing: 18) {
                            ForEach(chips, id: \.label) { chip in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(String(format: "%.0f", chip.value)) \(chip.unit)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(chip.color)
                                        .lineLimit(1)
                                    Text(chip.label)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "fork.knife.circle.fill")
                        Text(String(localized: "Estimated with FoodFinder", comment: "Meal share card footer"))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 8)
                .padding(.top, 14)
                .padding(.bottom, 8)
            }
            .padding(12)
            .frame(width: Self.width)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }

        @ViewBuilder private var photoView: some View {
            if let photo {
                MealFilledPhoto(image: photo)
            } else {
                LinearGradient(
                    colors: [Color.blue.opacity(0.35), Color.teal.opacity(0.3)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay {
                    Image(systemName: "fork.knife")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.bottom, 40)
                }
            }
        }

        private struct MacroChip {
            let label: String
            let value: Double
            let unit: String
            let color: Color
        }

        /// Only the macros the meal has.
        private var macroChips: [MacroChip] {
            [
                MacroChip(label: String(localized: "Fat", comment: "Fat macro"), value: content.fat, unit: "g", color: .orange),
                MacroChip(label: String(localized: "Protein", comment: "Protein macro"), value: content.protein, unit: "g", color: .red),
                MacroChip(label: String(localized: "Fiber", comment: "Fiber macro"), value: content.fiber, unit: "g", color: .green),
                MacroChip(label: String(localized: "Calories", comment: "Calories label"), value: content.calories, unit: "kcal", color: .secondary)
            ]
            .filter { $0.value.rounded() > 0 }
        }
    }

    /// Shares a meal as its share card through the system share sheet. The card is rendered when the button appears
    /// and again when the meal changes.
    struct MealShareButton: View {
        let content: MealShareContent
        /// Shows "Share" next to the icon, for a full-width action button.
        var showsTitle: Bool = false

        @State private var image: UIImage?

        private var title: String {
            String(localized: "Share", comment: "Share a meal as an image")
        }

        var body: some View {
            Group {
                if let image {
                    ShareLink(
                        item: Image(uiImage: image),
                        preview: SharePreview(content.title, image: Image(uiImage: image))
                    ) {
                        label
                    }
                } else {
                    Button {} label: {
                        label
                    }
                    .disabled(true)
                }
            }
            .accessibilityLabel(String(localized: "Share meal", comment: "Share a meal as an image, accessibility label"))
            .task(id: content) {
                image = await content.render()
            }
        }

        @ViewBuilder private var label: some View {
            if showsTitle {
                Label(title, systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
    }
}
