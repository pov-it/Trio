import Combine
import Foundation
import LoopKit
import Testing
import UserNotifications

@testable import Trio

/// Records `issueAlert` / `retractAlert` calls in order so tests can assert
/// the retract-then-issue re-arm semantics of `NotLoopingMonitor`. Every
/// other `TrioAlertManager` member is a no-op stub.
final class SpyAlertManager: TrioAlertManager {
    enum Call: Equatable {
        case retract(Alert.Identifier)
        case issue(Alert)
    }

    private(set) var callLog: [Call] = []
    private(set) var issuedAlerts: [Alert] = []
    private(set) var retractedIdentifiers: [Alert.Identifier] = []

    func issueAlert(_ alert: Alert) {
        callLog.append(.issue(alert))
        issuedAlerts.append(alert)
    }

    func retractAlert(identifier: Alert.Identifier) {
        callLog.append(.retract(identifier))
        retractedIdentifiers.append(identifier)
    }

    // MARK: - No-op stubs

    func register(responder _: AlertResponder, for _: String) {}
    func register(soundVendor _: AlertSoundVendor, for _: String) {}
    func unregister(managerIdentifier _: String) {}

    func handleAcknowledgement(identifier _: Alert.Identifier) {}
    func handleNotificationResponse(_: UNNotificationResponse) {}
    func acknowledgeAllOutstanding() {}
    func replayUnacknowledgedAlerts() {}
    @MainActor func applySnooze(for _: TimeInterval) async {}
    func clearPendingNonCriticalNotifications() {}

    var muter: AlertMuter { AlertMuter() }
    let modalScheduler = TrioModalAlertScheduler()

    func soundURL(for _: Alert) -> URL? { nil }
}

@Suite("Trio Alerts: NotLoopingMonitor") struct NotLoopingMonitorTests {
    /// Reconstructed locally from the private statics in the source.
    private let criticalID = Alert.Identifier(
        managerIdentifier: "trio.aps",
        alertIdentifier: "loop.notActive"
    )
    private func warningID(_ step: Int) -> Alert.Identifier {
        Alert.Identifier(managerIdentifier: "trio.aps", alertIdentifier: "loop.notActive.w\(step)")
    }

    /// Steps are anchored to the last loop date, so the armed interval is a
    /// few milliseconds short of the nominal value by the time it is built.
    private func expectDelay(_ trigger: Alert.Trigger, _ minutes: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case let .delayed(interval) = trigger else {
            Issue.record("expected a delayed trigger, got \(trigger)", sourceLocation: sourceLocation)
            return
        }
        #expect(abs(interval - TimeInterval(minutes * 60)) < 5, sourceLocation: sourceLocation)
    }

    /// A store on its own `UserDefaults` suite so tests never read or write
    /// the app's real Device Alarms settings.
    private func makeStore(criticalMinutes: Int? = nil) -> DeviceAlertsStore {
        let suite = "NotLoopingMonitorTests.\(UUID().uuidString)"
        let store = DeviceAlertsStore(defaults: UserDefaults(suiteName: suite)!)
        if let criticalMinutes { store.notLoopingCriticalMinutes = criticalMinutes }
        return store
    }

    private func armLadder(criticalMinutes: Int? = nil) -> SpyAlertManager {
        let subject = PassthroughSubject<Date, Never>()
        let spy = SpyAlertManager()
        let monitor = NotLoopingMonitor(
            loopDates: subject.eraseToAnyPublisher(),
            trioAlertManager: spy,
            alarmSettings: makeStore(criticalMinutes: criticalMinutes)
        )
        subject.send(Date())
        _ = monitor // retain through the synchronous send
        return spy
    }

    @Test("Default Critical delay is 60 minutes") func defaultCriticalDelay() {
        #expect(makeStore().notLoopingCriticalMinutes == 60)
        #expect(DeviceAlertsStore.notLoopingCriticalMinuteOptions.first == 0)
        #expect(DeviceAlertsStore.notLoopingCriticalMinuteOptions.contains(60))
    }

    @Test("By default two reminders come before a critical at 60 minutes") func armsDefaultLadder() {
        let spy = armLadder()
        #expect(spy.issuedAlerts.count == 3)

        let warnings = spy.issuedAlerts.filter { $0.identifier != criticalID }
        #expect(warnings.count == 2)
        for (index, minutes) in [20, 40].enumerated() {
            let alert = warnings[index]
            #expect(alert.identifier == warningID(index + 1))
            expectDelay(alert.trigger, minutes)
            #expect(alert.interruptionLevel == .timeSensitive)
            #expect(alert.sound?.filename == DeviceAlertSeverity.timeSensitive.defaultSoundFilename)
        }
        guard let critical = spy.issuedAlerts.first(where: { $0.identifier == criticalID }) else {
            Issue.record("expected a critical escalation alert")
            return
        }
        expectDelay(critical.trigger, 60)
        #expect(critical.interruptionLevel == .critical)
    }

    @Test("A 120 minute delay arms five reminders and one critical") func armsFullLadder() {
        let spy = armLadder(criticalMinutes: 120)
        #expect(spy.issuedAlerts.count == 6)

        let warnings = spy.issuedAlerts.filter { $0.identifier != criticalID }
        #expect(warnings.count == 5)
        for (index, minutes) in [20, 40, 60, 80, 100].enumerated() {
            let alert = warnings[index]
            #expect(alert.identifier == warningID(index + 1))
            expectDelay(alert.trigger, minutes)
            #expect(alert.interruptionLevel == .timeSensitive)
        }
        guard let critical = spy.issuedAlerts.first(where: { $0.identifier == criticalID }) else {
            Issue.record("expected a critical escalation alert")
            return
        }
        expectDelay(critical.trigger, 120)
    }

    @Test("Turning the critical step off keeps only the reminders") func criticalOff() {
        let spy = armLadder(criticalMinutes: 0)
        #expect(spy.issuedAlerts.count == 5)
        #expect(!spy.issuedAlerts.contains { $0.identifier == criticalID })
        #expect(spy.issuedAlerts.allSatisfy { $0.interruptionLevel == .timeSensitive })
    }

    @Test("A 30 minute delay keeps one reminder before the critical") func shortCriticalDelay() {
        let spy = armLadder(criticalMinutes: 30)
        #expect(spy.issuedAlerts.map(\.identifier) == [warningID(1), criticalID])
        if let critical = spy.issuedAlerts.last { expectDelay(critical.trigger, 30) }
    }

    @Test("Changing the delay re-arms the ladder from the same anchor") func changingDelayReArms() async {
        let subject = PassthroughSubject<Date, Never>()
        let spy = SpyAlertManager()
        let store = makeStore()
        let monitor = NotLoopingMonitor(
            loopDates: subject.eraseToAnyPublisher(),
            trioAlertManager: spy,
            alarmSettings: store
        )
        subject.send(Date())
        #expect(spy.issuedAlerts.count == 3)

        store.notLoopingCriticalMinutes = 120
        // The change is delivered on the main queue.
        for _ in 0 ..< 50 where spy.issuedAlerts.count < 9 {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(spy.issuedAlerts.count == 9)
        _ = monitor
    }

    @Test("Every step is retracted before anything is re-armed") func retractsWholeLadderFirst() {
        let spy = armLadder()
        let firstIssue = spy.callLog.firstIndex { if case .issue = $0 { return true }
            return false }
        let lastRetract = spy.callLog.lastIndex { if case .retract = $0 { return true }
            return false }
        guard let firstIssue, let lastRetract else {
            Issue.record("expected both retracts and issues")
            return
        }
        #expect(lastRetract < firstIssue)
        #expect(spy.retractedIdentifiers.count == 6)
        #expect(Set(spy.retractedIdentifiers) == Set([criticalID] + (1 ... 5).map(warningID)))
    }

    @Test("A recovered loop re-arms the whole ladder again") func reArmsOnEachSuccess() {
        let subject = PassthroughSubject<Date, Never>()
        let spy = SpyAlertManager()
        let monitor = NotLoopingMonitor(
            loopDates: subject.eraseToAnyPublisher(),
            trioAlertManager: spy,
            alarmSettings: makeStore(criticalMinutes: 120)
        )

        subject.send(Date())
        subject.send(Date())

        #expect(spy.issuedAlerts.count == 12)
        #expect(spy.retractedIdentifiers.count == 12)
        _ = monitor
    }

    @Test("Reminder identifiers resolve to the Time-Sensitive tier") func warningsAreCatalogedTimeSensitive() {
        for step in 1 ... 5 {
            guard let entry = AlertCatalogRegistry.lookup(warningID(step)) else {
                Issue.record("warning step \(step) has no catalog entry")
                return
            }
            #expect(entry.interruptionLevel == .timeSensitive)
            #expect(entry.concept == .notLooping)
        }
        #expect(AlertCatalogRegistry.lookup(criticalID)?.interruptionLevel == .critical)
    }

    @Test("Every step is delayed, never immediate") func allStepsDelayed() {
        for alert in armLadder(criticalMinutes: 120).issuedAlerts {
            #expect(alert.trigger != .immediate)
        }
    }
}
