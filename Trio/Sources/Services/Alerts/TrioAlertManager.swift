import Combine
import Foundation
import LoopKit
import Swinject
import UIKit
import UserNotifications

protocol TrioAlertManager: AnyObject {
    func issueAlert(_ alert: Alert)
    func retractAlert(identifier: Alert.Identifier)
    /// Re-presents unacknowledged history alerts after a cold start — the
    /// in-app presentation state dies with the process, but the history
    /// entry and the OS-side notifications survive.
    func replayUnacknowledgedAlerts()

    func register(responder: AlertResponder, for managerIdentifier: String)
    func register(soundVendor: AlertSoundVendor, for managerIdentifier: String)
    func unregister(managerIdentifier: String)

    func handleAcknowledgement(identifier: Alert.Identifier)
    func handleNotificationResponse(_ response: UNNotificationResponse)
    func acknowledgeAllOutstanding()
    /// Canonical snooze entry point used by every snooze surface:
    /// Snooze module, phone UN action, watch UN action, in-app banner.
    /// Persists snoozeUntilDate, mutes AlertMuter, clears any pending
    /// non-critical UNs, broadcasts `SnoozeObserver`.
    @MainActor func applySnooze(for duration: TimeInterval) async
    /// Removes pending + already-delivered non-critical user notifications
    /// posted via the new alert pipeline. Used internally when a snooze
    /// begins so previously-scheduled delayed alerts (e.g. not-looping)
    /// don't fire during the snooze window. Critical UNs are left in
    /// place — they pierce snooze by design.
    func clearPendingNonCriticalNotifications()

    var muter: AlertMuter { get }
    var modalScheduler: TrioModalAlertScheduler { get }

    func soundURL(for alert: Alert) -> URL?
}

final class BaseTrioAlertManager: TrioAlertManager, Injectable {
    private struct WeakRef {
        weak var ref: AnyObject?
    }

    static let managerIdentifier = "Trio"
    static let soundsDirectoryName = "Sounds"

    @Injected() private var alertHistoryStorage: AlertHistoryStorage!
    @Injected() private var broadcaster: Broadcaster!

    let muter: AlertMuter
    private let throttler: AlertThrottler
    private let soundLoader: AlertSoundLoader
    /// Created lazily on first main-actor access. `CriticalAlertAudioPlayer`
    /// is `@MainActor` (its `MPVolumeView` + `Timer` members require main),
    /// but `BaseTrioAlertManager.init` runs on the Swinject resolve thread.
    @MainActor private var criticalAudioPlayer: CriticalAlertAudioPlayer?
    /// Preferred audible channel on iOS 26+. Falls back to `criticalAudioPlayer`
    /// when AlarmKit is unavailable or the user hasn't authorized it.
    @MainActor private var alarmScheduler: CriticalAlertAlarmScheduler?
    /// Mirror of `CriticalAlertAlarmScheduler.isAuthorizedAndAvailable`, read
    /// off the main actor so `issueAlert` can decide synchronously whether
    /// AlarmKit will sound this alert.
    private var alarmKitAvailable = false
    /// Mirror of `UNNotificationSettings.criticalAlertSetting == .enabled`.
    /// When true, the critical user notification is the only audible channel.
    private let criticalAuthLock = NSLock()
    private var _criticalAlertsAuthorized = false
    private var criticalAlertsAuthorized: Bool {
        get {
            criticalAuthLock.lock()
            defer { criticalAuthLock.unlock() }
            return _criticalAlertsAuthorized
        }
        set {
            criticalAuthLock.lock()
            defer { criticalAuthLock.unlock() }
            _criticalAlertsAuthorized = newValue
        }
    }

    private let fallbackAudio = FallbackAudioOwnership()

    let modalScheduler: TrioModalAlertScheduler
    private let userNotificationScheduler: TrioUserNotificationAlertScheduler

    private let queue = DispatchQueue(label: "BaseTrioAlertManager.queue")
    private var responders: [String: WeakRef] = [:]
    private var soundVendors: [String: WeakRef] = [:]
    private var liveAlerts: [Alert.Identifier: Alert] = [:]

    init(resolver: Resolver) {
        muter = AlertMuter()
        throttler = AlertThrottler()
        let soundsRoot = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)
            .last!
            .appendingPathComponent(Self.soundsDirectoryName, isDirectory: true)
        soundLoader = AlertSoundLoader(destination: soundsRoot)
        modalScheduler = TrioModalAlertScheduler()
        userNotificationScheduler = TrioUserNotificationAlertScheduler(
            notificationCenter: UNUserNotificationCenter.current()
        )
        injectServices(resolver)
        modalScheduler.responder = self
        userNotificationScheduler.responder = self
        // Rehydrate the in-memory mute window from the persisted snoozeUntilDate
        // so a force-quit + relaunch during an active snooze still suppresses
        // non-critical alerts until the originally-chosen end time.
        let persistedSnoozeUntil = UserDefaults.standard
            .object(forKey: "UserNotificationsManager.snoozeUntilDate") as? Date
        if let until = persistedSnoozeUntil, until > Date() {
            muter.mute(for: until.timeIntervalSinceNow)
        }

        // Seed AlarmKit availability and Critical Alerts authorization now;
        // `didBecomeActive` refreshes them later. Without this an alarm firing
        // before the first foreground can stack the notification sound with
        // AlarmKit or the in-process player.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if alarmScheduler == nil { alarmScheduler = CriticalAlertAlarmScheduler() }
            alarmKitAvailable = alarmScheduler?.isAuthorizedAndAvailable ?? false
            await self.refreshCriticalAlertAuthorization()
        }

        // AlarmKit's Stop button runs an AppIntent in a fresh process slice
        // with no reference to this manager, so it routes through the shared
        // bridge. Register here; taps queued before this point are flushed.
        Task { @MainActor [weak self] in
            CriticalAlertAcknowledgementBridge.shared.setHandler { identifier in
                self?.handleAcknowledgement(identifier: identifier)
            }
        }

        // iOS doesn't fire `didReceive` on swipe for critical UNs, so we
        // can't rely on the callback for alerts that override Silence & DnD.
        // On foreground, mirror iOS: any banner whose UN is no longer in the
        // delivered list gets hidden.
        Foundation.NotificationCenter.default.addObserver(
            self,
            selector: #selector(reconcileBannersWithDeliveredNotifications),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func reconcileBannersWithDeliveredNotifications() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if alarmScheduler == nil { alarmScheduler = CriticalAlertAlarmScheduler() }
            alarmKitAvailable = alarmScheduler?.isAuthorizedAndAvailable ?? false
            await self.refreshCriticalAlertAuthorization()
        }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            // Without authorization nothing is ever "delivered", so a missing
            // notification carries no dismissal signal — bail entirely.
            guard settings.authorizationStatus == .authorized else { return }
            center.getDeliveredNotifications { delivered in
                center.getPendingNotificationRequests { pending in
                    guard let self else { return }
                    // Delivered ∪ pending — a replayed .delayed banner may fire
                    // moments before its OS notification moves pending→delivered.
                    let knownIDs = Set(
                        (delivered.map(\.request) + pending).compactMap { request -> Alert.Identifier? in
                            let userInfo = request.content.userInfo
                            guard
                                let managerId = userInfo[AlertUserInfoKey.managerIdentifier.rawValue] as? String,
                                let alertId = userInfo[AlertUserInfoKey.alertIdentifier.rawValue] as? String
                            else { return nil }
                            return Alert.Identifier(managerIdentifier: managerId, alertIdentifier: alertId)
                        }
                    )
                    DispatchQueue.main.async {
                        let stale = self.modalScheduler.active
                            .map(\.identifier)
                            .filter { !knownIDs.contains($0) }
                        for identifier in stale {
                            // The notification is gone from Notification Center —
                            // same gesture as swiping it away, so treat it as a
                            // dismissal: ack (history + device) + 15-min snooze.
                            self.requestSnooze(identifier: identifier, duration: 15 * 60)
                            self.modalScheduler.unschedule(identifier: identifier)
                        }
                    }
                }
            }
        }
    }

    /// Refreshes whether iOS will actually play a critical notification sound.
    /// The entitlement can be present while the user has denied Critical Alerts;
    /// only `.enabled` counts. Anything else must use AlarmKit or the audio player.
    private func refreshCriticalAlertAuthorization() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        criticalAlertsAuthorized = settings.criticalAlertSetting == .enabled
    }

    /// AlarmKit, or the in-process player when AlarmKit cannot schedule.
    /// Caller has already confirmed Critical Alerts are not authorized and
    /// that `generation` still owns `alert`.
    @MainActor private func playFallbackNow(_ alert: Alert, soundName: String, generation: Int) {
        guard fallbackAudio.isCurrent(generation: generation, identifier: alert.identifier) else { return }
        if alarmScheduler == nil { alarmScheduler = CriticalAlertAlarmScheduler() }
        let scheduled = alarmScheduler?.scheduleAlarm(for: alert) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                guard self.fallbackAudio.isCurrent(generation: generation, identifier: alert.identifier) else { return }
                self.playAudioFallback(soundNamed: soundName)
            }
        } ?? false
        guard !scheduled else { return }
        guard fallbackAudio.isCurrent(generation: generation, identifier: alert.identifier) else { return }
        playAudioFallback(soundNamed: soundName)
    }

    /// Confirms Critical Alerts authorization, then either leaves the critical
    /// user notification as the only sound or starts AlarmKit / the audio player
    /// with the notification silenced.
    @MainActor private func finishCriticalChannel(
        _ alert: Alert,
        generation: Int,
        believedAuthorized: Bool
    ) async {
        await refreshCriticalAlertAuthorization()
        guard fallbackAudio.isCurrent(generation: generation, identifier: alert.identifier) else { return }
        guard let chosen = alert.sound?.filename else { return }
        let soundName = TrioAlertAudiblePlan.fallbackSoundFilename(for: chosen)
        if criticalAlertsAuthorized {
            // Drop any looping player left by an earlier fallback so it cannot
            // stack on the critical notification.
            criticalAudioPlayer?.stop()
            if alarmScheduler == nil { alarmScheduler = CriticalAlertAlarmScheduler() }
            alarmScheduler?.cancelAlarm(for: alert.identifier)
            if !believedAuthorized {
                userNotificationScheduler.schedule(
                    alert,
                    muted: false,
                    soundURL: soundLoader.url(for: alert),
                    silenced: false
                )
            }
            _ = fallbackAudio.cancel(alert.identifier)
            return
        }
        if believedAuthorized {
            userNotificationScheduler.schedule(
                alert,
                muted: false,
                soundURL: soundLoader.url(for: alert),
                silenced: true
            )
        }
        guard fallbackAudio.isCurrent(generation: generation, identifier: alert.identifier) else { return }
        playFallbackNow(alert, soundName: soundName, generation: generation)
    }

    /// Stops AlarmKit / the looping player when this alert owns them.
    /// A different owner (for example an urgent-low still outside bulk snooze)
    /// is left running.
    private func stopFallbackAudio(for identifier: Alert.Identifier) {
        guard fallbackAudio.cancel(identifier) else {
            Task { @MainActor in
                if self.alarmScheduler == nil { self.alarmScheduler = CriticalAlertAlarmScheduler() }
                self.alarmScheduler?.cancelAlarm(for: identifier)
            }
            return
        }
        Task { @MainActor in
            self.criticalAudioPlayer?.stop()
            if self.alarmScheduler == nil { self.alarmScheduler = CriticalAlertAlarmScheduler() }
            self.alarmScheduler?.cancelAlarm(for: identifier)
        }
    }

    /// Home-bell snooze. Stops a looping fallback for glucose types the bell
    /// covers. Urgent-low is not bulk-snoozed and keeps sounding.
    @MainActor private func stopBulkSnoozedFallbackAudio() {
        guard let owner = fallbackAudio.currentOwner,
              FallbackAudioOwnership.shouldStopForBulkSnooze(owner: owner),
              fallbackAudio.cancel(owner)
        else { return }
        criticalAudioPlayer?.stop()
        if alarmScheduler == nil { alarmScheduler = CriticalAlertAlarmScheduler() }
        alarmScheduler?.cancelAlarm(for: owner)
    }

    @MainActor private func playAudioFallback(soundNamed soundName: String) {
        if criticalAudioPlayer == nil { criticalAudioPlayer = CriticalAlertAudioPlayer() }
        criticalAudioPlayer?.play(soundNamed: soundName)
    }

    // MARK: - Issue / Retract

    func issueAlert(_ alert: Alert) {
        debug(
            .service,
            "TrioAlertManager.issueAlert \(alert.identifier.value) level=\(alert.interruptionLevel)"
        )

        let now = Date()
        let fireDate: Date
        switch alert.trigger {
        case .immediate: fireDate = now
        case let .delayed(interval),
             let .repeating(interval): fireDate = now.addingTimeInterval(interval)
        }

        // Catalog-known alerts (pump, CGM lifecycle, Trio algorithm) get the
        // user's Device Alarms tier config applied — tone, Play Sound,
        // Override Silence & Focus, day/night window. Everything else
        // (Trio-internal glucose, owned by `GlucoseAlertCoordinator`) is
        // passed through with the level and sound its producer chose.
        let effective: Alert
        if let entry = AlertCatalogRegistry.lookup(alert.identifier) {
            // Tier comes from the catalog, never from the post-override
            // level: a Time-Sensitive alarm with "Override Silence & Focus"
            // on still snoozes and configures as Time-Sensitive.
            guard let tier = DeviceAlertSeverity(level: entry.interruptionLevel) else { return }

            // Per-tier snooze. Critical tier ignores snooze.
            if tier != .critical, DeviceAlertsStore.shared.isTierSnoozed(tier, at: fireDate) {
                debug(.service, "TrioAlertManager dropped \(alert.identifier.value): tier \(tier) snoozed")
                return
            }
            // nil = every variant in the tier disabled, user opted out.
            let isNight = GlucoseAlertsStore.shared.configuration.isNight(at: now)
            guard let config = DeviceAlertsStore.shared.config(for: tier, at: now, isNight: isNight) else {
                debug(
                    .service,
                    "TrioAlertManager dropped \(alert.identifier.value): all variants in tier \(tier) disabled"
                )
                return
            }
            effective = Self.applyDeviceSeverityConfig(config, entry: entry, to: alert)
        } else {
            effective = alert
        }

        // Critical alerts pierce the snooze/mute window. Everything else is
        // suppressed entirely while muted (no modal, no UN sound, no critical
        // audio fallback).
        if effective.interruptionLevel != .critical, muter.shouldMute(at: fireDate) {
            debug(.service, "TrioAlertManager muted \(effective.identifier.value) (snooze window active)")
            return
        }
        guard throttler.shouldDeliver(effective) else {
            debug(.service, "TrioAlertManager throttled \(effective.identifier.value)")
            return
        }
        queue.async {
            self.liveAlerts[effective.identifier] = effective
        }
        recordIssued(effective)
        let muted = muter.shouldMute(at: now)
        modalScheduler.schedule(effective)
        let plan = TrioAlertAudiblePlan.make(
            interruptionLevel: effective.interruptionLevel,
            soundFilename: effective.sound?.filename,
            muted: muted,
            criticalAlertsAuthorized: criticalAlertsAuthorized
        )
        // Critical tones ignore the global mute flag inside the scheduler so
        // urgent-low still pierces Focus. `silenceNotification` is only set
        // when the fallback owns the tone.
        userNotificationScheduler.schedule(
            effective,
            muted: muted,
            soundURL: soundLoader.url(for: effective),
            silenced: plan.silenceNotification
        )
        // Confirm authorization before any fallback starts. Delayed alerts do
        // this in `alertDidFire`, when the notification actually fires.
        guard effective.interruptionLevel == .critical, effective.sound?.filename != nil else { return }
        guard case .immediate = effective.trigger else { return }
        let ticket = fallbackAudio.begin(effective.identifier)
        let believedAuthorized = criticalAlertsAuthorized
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let replaced = ticket.replaced {
                if self.alarmScheduler == nil { self.alarmScheduler = CriticalAlertAlarmScheduler() }
                self.alarmScheduler?.cancelAlarm(for: replaced)
            }
            await self.finishCriticalChannel(
                effective,
                generation: ticket.generation,
                believedAuthorized: believedAuthorized
            )
        }
    }

    /// Overlays the user's Device Alarms tier config onto a catalog-known
    /// alert. Plugins issue their alerts without a sound, so this is what
    /// gives a pump/CGM alarm the tone the user picked — and what engages
    /// `CriticalAlertAudioPlayer`, which needs a filename to play.
    /// Static so tests can exercise it without the Swinject graph.
    static func applyDeviceSeverityConfig(
        _ config: DeviceAlertSeverityConfig,
        entry: Alert.CatalogEntry,
        to alert: Alert
    ) -> Alert {
        Alert(
            identifier: alert.identifier,
            foregroundContent: alert.foregroundContent,
            backgroundContent: alert.backgroundContent,
            trigger: alert.trigger,
            // Escalate only — the catalog level is the floor, so the override
            // toggle can't demote a Critical alarm or promote a Normal one
            // past what the catalog says it is.
            interruptionLevel: config.overridesSilenceAndDND ? .critical : entry.interruptionLevel,
            sound: config.playsSound ? .sound(name: config.soundFilename) : nil,
            metadata: alert.metadata
        )
    }

    func retractAlert(identifier: Alert.Identifier) {
        queue.async {
            self.liveAlerts.removeValue(forKey: identifier)
        }
        modalScheduler.unschedule(identifier: identifier)
        userNotificationScheduler.unschedule(identifier: identifier)
        throttler.reset(identifier: identifier)
        stopFallbackAudio(for: identifier)
        alertHistoryStorage.removeAlert(identifier: identifier.alertIdentifier)
    }

    /// Cold-start replay. Deliberately skips `recordIssued` (entry already
    /// exists), the UN scheduler (pending/delivered notifications survive
    /// termination at OS level), the throttler (a genuine producer re-issue
    /// must still deliver fully), and critical audio.
    func replayUnacknowledgedAlerts() {
        let now = Date()
        let entries = AlertColdStartReplay.newestPerIdentifier(
            alertHistoryStorage.unacknowledgedAlertsWithinLast24Hours()
        )
        let muted = muter.shouldMute(at: now)
        for entry in entries {
            switch AlertColdStartReplay.decision(
                for: entry,
                now: now,
                isTierSnoozed: { DeviceAlertsStore.shared.isTierSnoozed($0, at: now) },
                isMuted: muted
            ) {
            case let .replay(alert):
                debug(.service, "TrioAlertManager replaying \(alert.identifier.value)")
                queue.async { self.liveAlerts[alert.identifier] = alert }
                modalScheduler.schedule(alert)
            case .acknowledgeSilently:
                alertHistoryStorage.acknowledgeAlert(entry.issuedDate, nil)
            case .skip:
                break
            }
        }
    }

    // MARK: - Acknowledgement

    func handleAcknowledgement(identifier: Alert.Identifier) {
        modalScheduler.unschedule(identifier: identifier)
        userNotificationScheduler.unschedule(identifier: identifier)
        stopFallbackAudio(for: identifier)
        // All matching entries — replay + a genuine re-issue can coexist.
        alertHistoryStorage.acknowledgeAllEntries(
            managerIdentifier: identifier.managerIdentifier,
            alertIdentifier: identifier.alertIdentifier
        )
        queue.async {
            self.liveAlerts.removeValue(forKey: identifier)
        }
        acknowledgeOnDevice(identifier: identifier)
    }

    /// Forwards the user's response to the issuing device manager — pump alerts
    /// need this to also clear the alert on the device itself (e.g. pod beeps).
    /// Only device managers register as responders (currently just the pump
    /// manager), so Trio-internal alerts (glucose, not-looping, algorithm)
    /// never match and bail out here.
    private func acknowledgeOnDevice(identifier: Alert.Identifier) {
        guard let responder = queue.sync(execute: { responders[identifier.managerIdentifier]?.ref as? AlertResponder })
        else { return }
        responder.acknowledgeAlert(alertIdentifier: identifier.alertIdentifier) { error in
            if let error = error {
                debug(.service, "AlertManager ack failed for \(identifier.value): \(error)")
            }
        }
    }

    func handleNotificationResponse(_ response: UNNotificationResponse) {
        let userInfo = response.notification.request.content.userInfo
        guard
            let managerId = userInfo[AlertUserInfoKey.managerIdentifier.rawValue] as? String,
            let alertId = userInfo[AlertUserInfoKey.alertIdentifier.rawValue] as? String
        else { return }
        let identifier = Alert.Identifier(managerIdentifier: managerId, alertIdentifier: alertId)

        // Swipe = 15-min snooze (mirrors the in-app banner's swipe-up).
        // Tap and action buttons keep the full-ack path.
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            modalScheduler.snooze(identifier: identifier, duration: 15 * 60)
            userNotificationScheduler.unschedule(identifier: identifier)
            return
        }

        handleAcknowledgement(identifier: identifier)
    }

    func acknowledgeAllOutstanding() {
        let outstanding = alertHistoryStorage.unacknowledgedAlertsWithinLast24Hours()
        for entry in outstanding {
            let identifier = Alert.Identifier(
                managerIdentifier: entry.managerIdentifier,
                alertIdentifier: entry.alertIdentifier
            )
            handleAcknowledgement(identifier: identifier)
        }
    }

    private func clearPendingNonCriticalNotificationsAndWait() async {
        await withCheckedContinuation { continuation in
            let center = UNUserNotificationCenter.current()
            center.getPendingNotificationRequests { requests in
                let ids = requests
                    .filter { $0.content.interruptionLevel != .critical }
                    .map(\.identifier)
                if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
                center.getDeliveredNotifications { delivered in
                    let ids = delivered
                        .filter { $0.request.content.interruptionLevel != .critical }
                        .map(\.request.identifier)
                    if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
                    continuation.resume()
                }
            }
        }
    }

    func clearPendingNonCriticalNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests
                .filter { $0.content.interruptionLevel != .critical }
                .map(\.identifier)
            guard !ids.isEmpty else { return }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        center.getDeliveredNotifications { delivered in
            let ids = delivered
                .filter { $0.request.content.interruptionLevel != .critical }
                .map(\.request.identifier)
            guard !ids.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// Persisted under the same key UN reads, so a force-quit + relaunch
    /// during a snooze sees the same end-date.
    private static let snoozeUntilDateKey = "UserNotificationsManager.snoozeUntilDate"
    private static let legacyGlucoseNotificationID = "Trio.glucoseNotification"

    @MainActor func applySnooze(for duration: TimeInterval) async {
        let untilDate = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        UserDefaults.standard.set(untilDate, forKey: Self.snoozeUntilDateKey)

        // Legacy glucose-notification UN cleanup (the new pipeline uses
        // per-alarm identifiers; this catches anything still lingering
        // from older installs).
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.legacyGlucoseNotificationID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.legacyGlucoseNotificationID])

        if duration > 0 {
            muter.mute(for: duration)
            await clearPendingNonCriticalNotificationsAndWait()
            modalScheduler.clearNonCriticalBanners()
            // Stop a looping fallback for glucose types this snooze covers.
            // Urgent-low stays outside the bulk snooze and keeps its channel.
            stopBulkSnoozedFallbackAudio()
            // Libre's own glucose notifications are a second siren the home
            // bell does not otherwise reach. Sensor/battery alerts stay.
            LibreGlucoseAlarmSuppression.apply()
        } else {
            muter.unmute()
        }

        broadcaster.notify(SnoozeObserver.self, on: .main) { (observer: SnoozeObserver) in
            observer.snoozeDidChange(untilDate)
        }
    }

    // MARK: - Registry

    func register(responder: AlertResponder, for managerIdentifier: String) {
        queue.async {
            self.responders[managerIdentifier] = WeakRef(ref: responder as AnyObject)
        }
    }

    func register(soundVendor: AlertSoundVendor, for managerIdentifier: String) {
        queue.async {
            self.soundVendors[managerIdentifier] = WeakRef(ref: soundVendor as AnyObject)
        }
        soundLoader.copySounds(from: soundVendor, managerIdentifier: managerIdentifier)
    }

    func unregister(managerIdentifier: String) {
        queue.async {
            self.responders.removeValue(forKey: managerIdentifier)
            self.soundVendors.removeValue(forKey: managerIdentifier)
        }
    }

    func soundURL(for alert: Alert) -> URL? {
        soundLoader.url(for: alert)
    }

    // MARK: - Persistence bridge

    private func recordIssued(_ alert: Alert) {
        let entry = AlertEntry(
            alertIdentifier: alert.identifier.alertIdentifier,
            primitiveInterruptionLevel: alert.interruptionLevel.storedValue as? Decimal,
            issuedDate: Date(),
            managerIdentifier: alert.identifier.managerIdentifier,
            triggerType: alert.trigger.storedType,
            triggerInterval: alert.trigger.storedInterval as? Decimal,
            contentTitle: alert.foregroundContent?.title ?? alert.backgroundContent.title,
            contentBody: alert.foregroundContent?.body ?? alert.backgroundContent.body
        )
        alertHistoryStorage.addAlert(entry)
    }
}

extension BaseTrioAlertManager: TrioModalAlertResponder, TrioUserNotificationAlertResponder {
    func requestSnooze(identifier: Alert.Identifier, duration: TimeInterval) {
        // Dismissal is the user's response — full ack (history + device) first.
        handleAcknowledgement(identifier: identifier)
        let untilDate = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        if let glucoseType = GlucoseAlertType(slug: identifier.alertIdentifier) {
            broadcaster.notify(GlucoseSnoozeObserver.self, on: .main) { (observer: GlucoseSnoozeObserver) in
                observer.snoozeGlucoseType(glucoseType, until: untilDate)
            }
        } else if let entry = AlertCatalogRegistry.lookup(identifier),
                  let tier = DeviceAlertSeverity(level: entry.interruptionLevel),
                  tier != .critical
        {
            guard !entry.concept.isEscalationStep else { return }
            DeviceAlertsStore.shared.snoozeTier(tier, until: untilDate)
            dismissAlertsInTier(tier, excluding: identifier)
        } else {
            Task { @MainActor [weak self] in
                await self?.applySnooze(for: duration)
            }
        }
    }

    /// Same-tier siblings visible when the user snoozes one alert get the
    /// same treatment — acknowledged (history + device), not silently
    /// retracted with their history entries deleted.
    private func dismissAlertsInTier(_ tier: DeviceAlertSeverity, excluding: Alert.Identifier) {
        let toDismiss: [Alert.Identifier] = queue.sync {
            liveAlerts.compactMap { id, _ in
                guard id != excluding,
                      let entry = AlertCatalogRegistry.lookup(id),
                      !entry.concept.isEscalationStep,
                      DeviceAlertSeverity(level: entry.interruptionLevel) == tier
                else { return nil }
                return id
            }
        }
        for id in toDismiss {
            handleAcknowledgement(identifier: id)
        }
    }

    /// Convenience for the UN-action / Watch / Snooze-module paths that
    /// don't have an originating alert identifier — they all want global.
    func requestSnooze(duration: TimeInterval) {
        Task { @MainActor [weak self] in
            await self?.applySnooze(for: duration)
        }
    }

    func alertDidFire(_ alert: Alert) {
        // Authorized critical alerts already carry `criticalSoundNamed` on the
        // user notification armed at issue time. Re-check here so a denial
        // still gets AlarmKit or the audio player, and an approval does not
        // also start that fallback.
        guard alert.interruptionLevel == .critical, alert.sound?.filename != nil else { return }
        let ticket = fallbackAudio.begin(alert.identifier)
        let believedAuthorized = criticalAlertsAuthorized
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let replaced = ticket.replaced {
                if self.alarmScheduler == nil { self.alarmScheduler = CriticalAlertAlarmScheduler() }
                self.alarmScheduler?.cancelAlarm(for: replaced)
            }
            await self.finishCriticalChannel(
                alert,
                generation: ticket.generation,
                believedAuthorized: believedAuthorized
            )
        }
    }

    func isAlertActive(identifier: Alert.Identifier) -> Bool {
        queue.sync { liveAlerts[identifier] != nil }
    }

    func isSnoozeActive(at date: Date) -> Bool {
        muter.shouldMute(at: date)
    }
}

/// Observer for per-type glucose snoozes triggered from an in-app banner.
/// `GlucoseAlertCoordinator` registers and applies the snooze to its
/// `snoozedUntil` field on every matching `GlucoseAlert`.
protocol GlucoseSnoozeObserver {
    func snoozeGlucoseType(_ type: GlucoseAlertType, until: Date)
}

enum AlertUserInfoKey: String {
    case managerIdentifier = "trio.alert.managerIdentifier"
    case alertIdentifier = "trio.alert.alertIdentifier"
}

// MARK: - Muter

final class AlertMuter: ObservableObject {
    @Published private(set) var startDate: Date?
    @Published private(set) var duration: TimeInterval = 0

    func mute(for duration: TimeInterval, from start: Date = Date()) {
        startDate = start
        self.duration = duration
    }

    func unmute() {
        startDate = nil
        duration = 0
    }

    func shouldMute(at date: Date) -> Bool {
        guard let start = startDate else { return false }
        return date >= start && date < start.addingTimeInterval(duration)
    }

    var endsAt: Date? {
        guard let start = startDate else { return nil }
        return start.addingTimeInterval(duration)
    }
}

// MARK: - Throttler

final class AlertThrottler {
    private let queue = DispatchQueue(label: "AlertThrottler.queue")
    private var lastDelivered: [Alert.Identifier: Date] = [:]
    private let minimumInterval: TimeInterval = 5 * 60

    func shouldDeliver(_ alert: Alert) -> Bool {
        queue.sync {
            let now = Date()
            if let last = lastDelivered[alert.identifier], now.timeIntervalSince(last) < minimumInterval {
                return false
            }
            lastDelivered[alert.identifier] = now
            return true
        }
    }

    func reset(identifier: Alert.Identifier) {
        queue.sync { _ = lastDelivered.removeValue(forKey: identifier) }
    }
}

// MARK: - Sound loader

final class AlertSoundLoader {
    private let destination: URL
    private let fileManager: FileManager

    init(destination: URL, fileManager: FileManager = .default) {
        self.destination = destination
        self.fileManager = fileManager
        try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    func copySounds(from vendor: AlertSoundVendor, managerIdentifier: String) {
        guard let sourceBase = vendor.getSoundBaseURL() else { return }
        for sound in vendor.getSounds() {
            guard let filename = sound.filename else { continue }
            let source = sourceBase.appendingPathComponent(filename)
            let dest = destination.appendingPathComponent(Self.namespaced(managerIdentifier, filename))
            guard fileManager.fileExists(atPath: source.path) else { continue }
            if fileManager.fileExists(atPath: dest.path) { continue }
            try? fileManager.copyItem(at: source, to: dest)
        }
    }

    func url(for alert: Alert) -> URL? {
        guard let filename = alert.sound?.filename else { return nil }
        let url = destination
            .appendingPathComponent(Self.namespaced(alert.identifier.managerIdentifier, filename))
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// iOS only resolves `UNNotificationSoundName` against the flat top level of
    /// `Library/Sounds`, so vendor sounds are namespaced instead of nested.
    static func namespaced(_ managerIdentifier: String, _ filename: String) -> String {
        "\(managerIdentifier)-\(filename)"
    }
}
