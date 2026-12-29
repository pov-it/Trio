import SwiftUI
import UIKit

struct MealTitleMinYKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

extension AIInsights {
    /// Hold, then drag up or down. The track sits beside the control, never across it.
    struct PortionDragControl<Label: View>: View {
        var multiplier: Double
        var range: ClosedRange<Double> = FoodAnalysisResult.mealPortionRange
        var step: Double = 0.1
        var onTap: (() -> Void)?
        var onChange: (Double) -> Void
        /// Called when the control arms or disarms, so the host can lift the row above its neighbours.
        var onActiveChange: ((Bool) -> Void)?
        /// Photo controls draw a light track. Rows on a card draw a dark track.
        var trackOnPhoto: Bool = true
        /// List rows clip overflow, so FoodFinder draws the track in a parent overlay instead.
        var showsInlineTrack: Bool = true
        /// Reports the owner, control frame, live multiplier, range, and whether the hold is armed.
        var onTrackPresentation: ((UUID, CGRect, Double, ClosedRange<Double>, Bool) -> Void)?
        @ViewBuilder var label: () -> Label

        @State private var trackOwner = UUID()
        @State private var armed = false
        @State private var origin: Double?
        @State private var live: Double = 1
        @State private var touchTick = 0
        @State private var armTick = 0
        @State private var stepTick = 0
        @State private var pressed = false
        @State private var touchTravel: CGFloat = 0
        /// Non-nil from the first touch-down until the finger lifts or a scroll takes the touch.
        @State private var touchStarted: Date?
        @State private var anchorY: CGFloat?
        @State private var latestY: CGFloat?
        @State private var holdTask: Task<Void, Never>?
        /// Bumped when a touch is finished, so a deferred cancellation reset cannot also fire the tap.
        @State private var touchEpoch = 0
        /// Resets when a scroll view cancels the drag, which does not call `onEnded`.
        @GestureState private var fingerDown = false

        var body: some View {
            label()
                .scaleEffect(pressed ? 1.06 : 1)
                .overlay {
                    // Centered on the control itself, so it unfolds from under the finger.
                    if armed, showsInlineTrack {
                        PortionDragTrack(multiplier: live, range: range, onPhoto: trackOnPhoto)
                            .fixedSize()
                            .allowsHitTesting(false)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onChange(of: armed) { _, _ in
                                reportTrack(geo.frame(in: .named("foodFinderPortionTrack")))
                            }
                            .onChange(of: live) { _, _ in
                                guard armed else { return }
                                reportTrack(geo.frame(in: .named("foodFinderPortionTrack")))
                            }
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(pointer)
                .onAppear {
                    live = multiplier
                }
                .onChange(of: armed) { _, isArmed in
                    onActiveChange?(isArmed)
                }
                .onChange(of: multiplier) { _, newValue in
                    if !armed { live = newValue }
                }
                .onChange(of: fingerDown) { _, down in
                    guard !down else { return }
                    // A scroll cancellation never calls `onEnded`. Wait one turn so a real
                    // lift can claim the tap first; if it does not, only reset the control.
                    let epoch = touchEpoch
                    Task { @MainActor in
                        await Task.yield()
                        guard epoch == touchEpoch else { return }
                        finishTouch(allowTap: false)
                    }
                }
                .sensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: touchTick)
                .sensoryFeedback(.impact(weight: .medium, intensity: 0.9), trigger: armTick)
                .sensoryFeedback(.selection, trigger: stepTick)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    onTap?()
                }
                .accessibilityAdjustableAction { direction in
                    let next: Double
                    switch direction {
                    case .increment:
                        next = min(range.upperBound, multiplier + step)
                    case .decrement:
                        next = max(range.lowerBound, multiplier - step)
                    @unknown default:
                        return
                    }
                    onChange(next)
                }
        }

        /// Follows the finger without taking the scroll. The hold timer, not this drag, arms the control.
        private var pointer: some Gesture {
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($fingerDown) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    // Touch-down arrives here at once, so a quick tap is never missed.
                    if touchStarted == nil { beginHold() }
                    latestY = value.location.y
                    touchTravel = max(touchTravel, hypot(value.translation.width, value.translation.height))
                    guard armed, let origin else { return }
                    if anchorY == nil {
                        anchorY = value.location.y
                        return
                    }
                    guard let anchorY else { return }
                    let next = PortionDragMath.multiplier(
                        start: origin,
                        translationY: value.location.y - anchorY,
                        step: step,
                        range: range
                    )
                    if abs(next - live) > 0.001 {
                        stepTick += 1
                        live = next
                        onChange(next)
                    }
                }
                .onEnded { value in
                    if touchStarted == nil {
                        // The touch-down was never seen (a very fast tap). Still honour the tap.
                        if hypot(value.translation.width, value.translation.height) < 12 {
                            onTap?()
                        }
                        return
                    }
                    finishTouch(allowTap: true)
                }
        }

        /// Starts a fresh touch. A tap is any release before the hold arms; there is no dead zone.
        /// After a short delay a light tick says it can be held, and the hold arms the multiplier.
        private func beginHold() {
            holdTask?.cancel()
            touchTravel = 0
            touchStarted = Date()
            origin = nil
            anchorY = nil
            armed = false
            pressed = true
            holdTask = Task { @MainActor in
                // A light tick shortly after touch-down says the control can be held. No visual hint.
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, touchStarted != nil, touchTravel < 10 else { return }
                touchTick += 1
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard !Task.isCancelled, touchStarted != nil, touchTravel < 24 else { return }
                armTick += 1
                origin = multiplier
                live = multiplier
                anchorY = latestY
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    armed = true
                }
            }
        }

        private func reportTrack(_ frame: CGRect) {
            guard !showsInlineTrack else { return }
            onTrackPresentation?(trackOwner, frame, live, range, armed)
        }

        /// Clears every touch flag. Only a real finger-lift may open the editor or the bolus calculator.
        private func finishTouch(allowTap: Bool) {
            guard pressed || armed || holdTask != nil else { return }
            holdTask?.cancel()
            holdTask = nil
            let travel = touchTravel
            let wasArmed = armed
            touchEpoch += 1
            touchStarted = nil
            touchTravel = 0
            latestY = nil
            origin = nil
            anchorY = nil
            withAnimation(.easeOut(duration: 0.18)) {
                armed = false
                pressed = false
            }
            if allowTap, !wasArmed, travel < 12 {
                onTap?()
            }
        }
    }

    /// Separate vertical scale shown while a portion drag is active.
    struct PortionDragTrack: View {
        var multiplier: Double
        var range: ClosedRange<Double>
        var onPhoto: Bool = true

        var body: some View {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.caption2.weight(.bold))
                Text(String(localized: "MORE", comment: "Portion drag increase"))
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 3, height: 30)
                Text("×" + Self.label(multiplier))
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 44, height: 22)
                    .background(Capsule().fill(Color.white))
                    .foregroundStyle(.black)
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 3, height: 30)
                Text(String(localized: "LESS", comment: "Portion drag decrease"))
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "minus")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(onPhoto ? Color.white : Color.primary)
            .padding(.vertical, 10)
            .frame(width: 64)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(onPhoto ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(UIColor.secondarySystemBackground)))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.primary.opacity(onPhoto ? 0.28 : 0.12), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .accessibilityHidden(true)
        }

        static func label(_ value: Double) -> String {
            if abs(value - value.rounded()) < 0.05 {
                return String(format: "%.0f", value)
            }
            return String(format: "%.1f", value)
        }
    }

    /// A small round mark for one source. The colour tells the shop or database; it carries no other meaning.
    struct FoodSourceDotView: View {
        let citation: FoodSourceCitation
        var isSelected: Bool
        var deviates: Bool
        var size: CGFloat = 10

        static func color(for citation: FoodSourceCitation) -> Color {
            switch citation.source {
            case .aiEstimate:
                return .orange
            case .openFoodFacts:
                return Color(red: 0.13, green: 0.62, blue: 0.30)
            case .usda:
                return Color(red: 0.45, green: 0.30, blue: 0.75)
            case .ah:
                return Color(red: 0.0, green: 0.60, blue: 0.88)
            case .web:
                if let store = FoodFinderStores.store(forDomain: citation.domain) {
                    switch store.key {
                    case "jumbo": return Color(red: 0.98, green: 0.78, blue: 0.0)
                    case "lidl": return Color(red: 0.0, green: 0.30, blue: 0.70)
                    case "aldi": return Color(red: 0.0, green: 0.20, blue: 0.50)
                    case "plus": return Color(red: 0.0, green: 0.55, blue: 0.25)
                    case "picnic": return Color(red: 0.93, green: 0.20, blue: 0.20)
                    case "dirk": return Color(red: 0.85, green: 0.10, blue: 0.15)
                    default: break
                    }
                }
                // Other sites: a steady colour per site, so the same site always looks the same.
                let hash = citation.domain.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 360 }
                return Color(hue: Double(hash) / 360, saturation: 0.55, brightness: 0.75)
            }
        }

        var body: some View {
            Circle()
                .fill(Self.color(for: citation))
                .frame(width: size, height: size)
                .overlay {
                    if deviates {
                        Circle().stroke(Color.orange, lineWidth: 2)
                            .frame(width: size + 4, height: size + 4)
                    } else if isSelected {
                        Circle().stroke(Color.primary.opacity(0.85), lineWidth: 1.5)
                            .frame(width: size + 5, height: size + 5)
                    }
                }
                .frame(width: size + 6, height: size + 6)
        }
    }

    struct FoodSourceBadgeIcon: View {
        var source: FoodSourceID
        var size: CGFloat = 14

        var body: some View {
            switch source {
            case .openFoodFacts:
                FoodSourceMark(letters: "OFF", fill: Color(red: 0.13, green: 0.55, blue: 0.24))
                    .frame(width: size + 10, height: size)
            case .usda:
                FoodSourceMark(letters: "USDA", fill: Color(red: 0.12, green: 0.27, blue: 0.55))
                    .frame(width: size + 16, height: size)
            case .ah:
                FoodSourceMark(letters: "AH", fill: Color(red: 0.0, green: 0.36, blue: 0.72))
                    .frame(width: size + 6, height: size)
            case .web:
                Image(systemName: "globe")
                    .font(.system(size: size - 2, weight: .semibold))
            case .aiEstimate:
                Image(systemName: "sparkles")
                    .font(.system(size: size - 2, weight: .semibold))
            }
        }
    }

    private struct FoodSourceMark: View {
        var letters: String
        var fill: Color

        var body: some View {
            Text(letters)
                .font(.system(size: 8, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(fill, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    /// Carbs hero, the round action buttons beside it, and one row of macros underneath.
    /// Every number is monospaced and sits in a fixed cell, so a changing portion never moves the layout.
    struct MealMacroOverlay<Trailing: View>: View {
        var carbs: Double
        var fat: Double
        var protein: Double
        var fiber: Double
        var calories: Double
        @ViewBuilder var trailing: () -> Trailing

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ZStack(alignment: .leading) {
                            // Reserves room for three digits and a decimal so the unit never moves.
                            Text("000.0").hidden()
                            Text(PortionDragTrack.label(carbs))
                                .foregroundStyle(Color(red: 0.36, green: 0.62, blue: 0.98))
                        }
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        Text(String(localized: "g carbs", comment: "FoodFinder carbs hero unit"))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer(minLength: 8)
                    trailing()
                }
                // Above the macro row, so an unfolded portion slider is never covered by the calories.
                .zIndex(1)
                HStack(spacing: 8) {
                    macroCell(String(localized: "Fat", comment: "Fat macro"), fat, Color(red: 0.98, green: 0.78, blue: 0.22))
                    macroCell(String(localized: "Protein", comment: "Protein macro"), protein, Color(red: 0.96, green: 0.45, blue: 0.45))
                    macroCell(String(localized: "Fiber", comment: "Fiber macro"), fiber, Color(red: 0.45, green: 0.82, blue: 0.55))
                    macroCell("kcal", calories, .white, whole: true)
                }
                .font(.subheadline.weight(.semibold))
            }
            .shadow(color: .black.opacity(0.55), radius: 6, y: 2)
        }

        /// One value with its label. It shrinks before it would wrap, so neither the number nor the word splits.
        private func macroCell(_ title: String, _ value: Double, _ color: Color, whole: Bool = false) -> some View {
            HStack(spacing: 3) {
                Text(whole ? "\(Int(value.rounded()))" : PortionDragTrack.label(value))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    struct MealGlassIconButton: View {
        var systemImage: String
        var filled: Bool = false
        var accessibilityLabel: String

        var body: some View {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background {
                    if filled {
                        Circle().fill(Color(red: 0.18, green: 0.48, blue: 0.95))
                    } else {
                        Circle().fill(.ultraThinMaterial)
                    }
                }
                .overlay(Circle().stroke(Color.white.opacity(filled ? 0 : 0.35), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                .accessibilityLabel(accessibilityLabel)
        }
    }

    /// Fills the proposed frame and crops overflow. A wide photo used with `scaledToFill`
    /// otherwise reports a layout width larger than the screen, which pushes trailing buttons off-screen.
    struct MealFilledPhoto: View {
        let image: UIImage

        var body: some View {
            Color.clear
                .overlay {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                // `clipped()` hides overflow but does not limit hit testing.
                .contentShape(Rectangle())
        }
    }

    struct MealPhotoViewer: View {
        let image: UIImage
        let title: String
        var subtitle: String?
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityLabel(String(localized: "Close photo", comment: "Close the full-screen meal photo"))
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    Spacer()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(
                        LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                    )
                }
            }
        }
    }

    struct MultiplierAmountEditor: View {
        let title: String
        @State var text: String
        var range: ClosedRange<Double>
        var onSave: (Double) -> Void
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    Section {
                        TextField("1", text: $text)
                            .keyboardType(.decimalPad)
                    } header: {
                        Text(title)
                    } footer: {
                        Text(String(localized: "Type a portion multiplier, or hold and drag the portion control.", comment: "Portion multiplier editor footer"))
                    }
                }
                .navigationTitle(String(localized: "Portion", comment: "Portion multiplier editor title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", comment: "Cancel multiplier edit")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", comment: "Save multiplier edit")) {
                            let parsed = Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0
                            let clamped = min(range.upperBound, max(range.lowerBound, parsed))
                            if parsed > 0 {
                                onSave(clamped)
                            }
                            dismiss()
                        }
                    }
                }
            }
            .presentationDetents([.height(220)])
        }
    }

    struct GramAmountEditor: View {
        let name: String
        @State var text: String
        var onSave: (Double) -> Void
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                Form {
                    Section {
                        TextField("0", text: $text)
                            .keyboardType(.decimalPad)
                    } header: {
                        Text(name)
                    } footer: {
                        Text(String(localized: "Grams of carbohydrate for this ingredient.", comment: "Ingredient gram editor footer"))
                    }
                }
                .navigationTitle(String(localized: "Amount", comment: "Ingredient gram editor title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", comment: "Cancel gram edit")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", comment: "Save gram edit")) {
                            let parsed = Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0
                            onSave(max(0, parsed))
                            dismiss()
                        }
                    }
                }
            }
            .presentationDetents([.height(220)])
        }
    }
}
