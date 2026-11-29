import Combine
import Foundation
import LoopKit
import Swinject

/// Escalating watchdog for a stalled loop. On every successful loop the
/// pending alarms are retracted and a fresh ladder is armed: a Time-Sensitive
/// reminder at 20, 40, 60, 80 and 100 minutes, then a Critical alarm after
/// the delay picked in Device Alarms (60 minutes by default, or off).
/// Reminders at or after the Critical step are left out, so the ladder ends
/// with the Critical alarm.
///
/// The whole ladder is armed up front rather than re-armed as each one fires.
/// `Alert.Trigger.delayed(interval:)` becomes a `UNTimeIntervalNotification-
/// Trigger`, so the OS owns every step and the Critical alarm still arrives
/// when iOS has suspended Trio — which is the overnight device-failure case
/// the Critical tier exists for. Re-arming as a chain, or counting loop
/// invocations, would both stop dead the moment the app stops running.
///
/// A loop that recovers at any point retracts the remaining steps, so a brief
/// connectivity drop never reaches Critical.
///
/// The reminders are Time-Sensitive (obey Silent mode and Focus, softer
/// tone); only the escalation is Critical. The alerts flow through
/// `TrioAlertManager` and inherit tier config from Device Alarms.
final class NotLoopingMonitor: Injectable {
    @Injected() private var apsManager: APSManager!
    @Injected() private var trioAlertManager: TrioAlertManager!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!

    private var lastLoopDate = Date()

    /// Minutes of staleness for each Time-Sensitive reminder step.
    private static let warningMinutes: [Int] = [20, 40, 60, 80, 100]

    /// Where the user's Critical delay lives. `0` means no Critical step.
    private let alarmSettings: DeviceAlertsStore

    /// Minutes of staleness before the alarm escalates to Critical, or nil
    /// when the Critical step is turned off.
    private var criticalMinutes: Int? {
        let minutes = alarmSettings.notLoopingCriticalMinutes
        return minutes > 0 ? minutes : nil
    }

    /// Critical escalation. Keeps the bare identifier so existing Critical
    /// tier configuration carries over.
    private static let alertID = Alert.Identifier(
        managerIdentifier: "trio.aps",
        alertIdentifier: "loop.notActive"
    )

    /// One identifier per reminder step — a single identifier cannot hold more
    /// than one pending notification, the later `add` would replace the earlier.
    private static func warningID(_ step: Int) -> Alert.Identifier {
        Alert.Identifier(managerIdentifier: "trio.aps", alertIdentifier: "loop.notActive.w\(step)")
    }

    private static var allIDs: [Alert.Identifier] {
        [alertID] + warningMinutes.indices.map { warningID($0 + 1) }
    }

    private var subscriptions = Set<AnyCancellable>()

    init(resolver: Resolver) {
        alarmSettings = DeviceAlertsStore.shared
        injectServices(resolver)
        subscribe(to: apsManager.lastLoopDateSubject.eraseToAnyPublisher())
        observeCriticalDelay()
        broadcaster.register(SnoozeObserver.self, observer: self)
    }

    /// Publisher-only seam for tests: assigns the alert manager directly and
    /// subscribes to a supplied loop-date publisher, avoiding the need to stub
    /// the full `APSManager` protocol.
    init(
        loopDates: AnyPublisher<Date, Never>,
        trioAlertManager: TrioAlertManager,
        alarmSettings: DeviceAlertsStore = DeviceAlertsStore.shared
    ) {
        self.alarmSettings = alarmSettings
        self.trioAlertManager = trioAlertManager
        subscribe(to: loopDates)
        observeCriticalDelay()
    }

    private func subscribe(to loopDates: AnyPublisher<Date, Never>) {
        loopDates
            .sink { [weak self] date in
                self?.lastLoopDate = date
                self?.rescheduleAlarm()
            }
            .store(in: &subscriptions)
    }

    /// A changed Critical delay re-arms from the same last-loop anchor, so it
    /// applies to the current window without waiting for the next loop.
    private func observeCriticalDelay() {
        alarmSettings.$notLoopingCriticalMinutes
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rescheduleAlarm() }
            .store(in: &subscriptions)
    }

    private func rescheduleAlarm() {
        // Retract first — clears pending UN, modal timer, and throttler so the
        // next issueAlert isn't blocked by 5-min duplicate suppression.
        for identifier in Self.allIDs {
            trioAlertManager.retractAlert(identifier: identifier)
        }

        // Skip when Trio isn't expected to be auto-enacting: open loop, an
        // active manual temp basal, or a suspended pump. In all three the
        // user has implicitly told Trio "don't loop right now"; a "Not
        // Looping" alarm would just be noise. nil injection (publisher-only
        // test seam) passes so the existing tests still exercise the
        // retract/reschedule plumbing.
        guard settingsManager?.settings.dosingMode.automation != AutomationLevel.off,
              apsManager?.isManualTempBasal != true,
              apsManager?.isSuspended != true
        else { return }

        let now = Date()
        let critical = criticalMinutes
        for (index, minutes) in Self.warningMinutes.enumerated() {
            if let critical, minutes >= critical { continue }
            issue(
                identifier: Self.warningID(index + 1),
                after: minutes,
                level: .timeSensitive,
                sound: DeviceAlertSeverity.timeSensitive.defaultSoundFilename,
                now: now
            )
        }
        if let critical {
            issue(identifier: Self.alertID, after: critical, level: .critical, sound: "honk.caf", now: now)
        }
    }

    /// The catalog decides the interruption level for `trio.aps` alerts, so the
    /// level passed here only matters if the entry is ever removed.
    ///
    /// Steps are measured from the last successful loop, not from `now`, so a
    /// mid-window re-arm keeps the original schedule. A step whose moment has
    /// already passed is skipped rather than fired late.
    private func issue(
        identifier: Alert.Identifier,
        after minutes: Int,
        level: Alert.InterruptionLevel,
        sound: String,
        now: Date
    ) {
        let fireDate = lastLoopDate.addingTimeInterval(TimeInterval(minutes * 60))
        let remaining = fireDate.timeIntervalSince(now)
        guard remaining > 0 else { return }
        let content = Alert.Content(
            title: String(localized: "Trio Not Active"),
            body: String(
                format: String(localized: "Last loop was more than %d min ago"),
                minutes
            ),
            acknowledgeActionButtonLabel: String(localized: "OK")
        )
        let alert = Alert(
            identifier: identifier,
            foregroundContent: content,
            backgroundContent: content,
            trigger: .delayed(interval: remaining),
            interruptionLevel: level,
            sound: .sound(name: sound)
        )
        trioAlertManager.issueAlert(alert)
    }
}

extension NotLoopingMonitor: SnoozeObserver {
    /// A snooze clears pending non-critical notifications wholesale, which
    /// would drop ladder steps scheduled past the end of the window as well as
    /// the ones inside it. Re-arm from the same anchor; `TrioAlertManager`
    /// drops the steps that fall inside the window and keeps the rest.
    @MainActor func snoozeDidChange(_: Date) {
        rescheduleAlarm()
    }
}
