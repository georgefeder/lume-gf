import Foundation
import OSLog
import SwiftData
import SwiftUI
#if !os(macOS)
    import BackgroundTasks
#endif
#if canImport(UIKit)
    import UIKit
#endif

/// The "follow the guide server" switch (default on in Lume GF).
nonisolated enum GuideSettings {
    static let followServerKey = "gf.guide.followServer"

    static var followServer: Bool {
        UserDefaults.standard.object(forKey: followServerKey) as? Bool ?? true
    }
}

/// The guide settings' status line, kept current by the scheduler.
@Observable
final class GuideStatus {
    static let shared = GuideStatus()
    private(set) var line = "Guide not updated yet"
    /// When the system last gave the app time to refresh the guide while it was closed (Georgs, 1 Nov: does the
    /// Apple TV refresh in the background as the iPhone does? Its diagnostics only email a summary to Lume).
    private(set) var backgroundLine = ""
    nonisolated static let lastBackgroundKey = "gf.guide.lastBackgroundRefresh"
    /// Apple TV: whether tvOS has cleared Lume's saved channels and guide (GFStoreWipes, Georgs, 8 Nov).
    private(set) var wipeLine = ""

    private init() {}

    func reload() {
        line = GuideStatusSummary.line(for: GuideScheduler.shared.enabledStates(), time: Self.when)
        let runs = GFBackgroundRuns.load()
        let last = UserDefaults.standard.object(forKey: Self.lastBackgroundKey) as? Date
        if runs.isEmpty {
            // wakes from before the list was kept: the last one only
            backgroundLine = last.map { "Last refreshed while closed: \(Self.when($0))" }
                ?? "Not refreshed while closed yet"
        } else {
            let clock: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
            backgroundLine = GFBackgroundRuns.line(runs, now: Date(), time: clock, when: Self.when)
        }
        wipeLine = GFStoreWipes.line(when: Self.when)
    }

    /// A time today, "yesterday" and a time, or the date and a time: a bare "21:48" read as later today when it was
    /// yesterday's (Georgs, 23 Oct).
    nonisolated static func when(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInYesterday(date) { return "yesterday \(time)" }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
    }
}

/// Keeps Lume GF's guide in step with the guide server: decides when a check is due (`GuideClock`), wakes the app
/// for it while it is open (a timer) and asks Apple for background time around the next due check.
final class GuideScheduler {
    static let shared = GuideScheduler()
    nonisolated static let refreshTaskID = "\(Bundle.main.bundleIdentifier ?? "lume").guide.refresh"
    nonisolated static let importTaskID = "\(Bundle.main.bundleIdentifier ?? "lume").guide.import"

    private var container: ModelContainer?
    private var timer: Task<Void, Never>?
    private var isActive = false
    /// Set once Lume's launch task has run its own first guide check (Lume's launch order stays as it is).
    private var launched = false
    /// The guide server's push said it just built a guide (GFGuidePush): the next check runs, due or not.
    private var serverAnnounced = false

    private init() {}

    func configure(container: ModelContainer) {
        self.container = container
    }

    /// The app's catalogue, for the followed shows' reminders (GFShowReminders).
    var currentContainer: ModelContainer? {
        container
    }

    /// Only enabled sources count, so a disabled or deleted source never keeps the guide "due".
    func enabledStates() -> [GuideSourceState] {
        guard let container else { return [] }
        let sources = (try? ModelContext(container).fetch(
            FetchDescriptor<EPGSource>(predicate: #Predicate { $0.isEnabled })
        )) ?? []
        return sources.map { GuideSourceStateStore.shared.state(for: $0.id) }
    }

    func nextCheck() -> Date {
        let raw = UserDefaults.standard.string(forKey: SyncFrequency.epgStorageKey) ?? ""
        return GuideClock.nextCheck(states: enabledStates(), followServer: GuideSettings.followServer,
                                    interval: Self.interval(EPGSyncFrequency.resolve(raw)))
    }

    /// Lume 3.6's guide intervals (six hours to weekly; a stored two hours or manual reads as daily, as in its settings).
    static func interval(_ frequency: EPGSyncFrequency) -> TimeInterval {
        switch frequency {
        case .sixHours: SyncFrequency.sixHours.interval
        case .daily: SyncFrequency.daily.interval
        case .everyThreeDays: SyncFrequency.everyThreeDays.interval
        case .weekly: SyncFrequency.weekly.interval
        }
    }

    func isDue(now: Date = Date()) -> Bool {
        serverAnnounced || nextCheck() <= now || (GuideRefresher.wholeImportAllowed && wholeImportDue(now: now))
    }

    /// A whole import a short wake left (changed channels: the wake took the changes only): due with the app open
    /// or in the overnight import, not again within 15 minutes of the last try.
    private func wholeImportDue(now: Date) -> Bool {
        guard let container else { return false }
        let sources = (try? ModelContext(container).fetch(
            FetchDescriptor<EPGSource>(predicate: #Predicate { $0.isEnabled })
        )) ?? []
        return sources.contains { GuideSourceStateStore.shared.state(for: $0.id).wholeImportDue(now: now) }
    }

    /// The enabled guide sources' addresses, for the push token's report (GFGuidePushClient).
    func enabledSourceURLs() -> [String] {
        guard let container else { return [] }
        return ((try? ModelContext(container).fetch(
            FetchDescriptor<EPGSource>(predicate: #Predicate { $0.isEnabled })
        )) ?? []).map(\.url)
    }

    /// The app finished launching (it is in the foreground).
    func appLaunched() {
        launched = true
        GFGuideReporter.noteDevice()
        GFLiveLog.shared.useGuideHost(enabledSourceURLs())
        #if canImport(UIKit)
            isActive = UIApplication.shared.applicationState != .background
        #else
            isActive = true
        #endif
        GuideStatus.shared.reload()
        GFLiveLog.shared.appActive(isActive)
        GFLiveLog.note("app launched\(isActive ? "" : " in the background")")
        if isActive { armTimer() }
        refreshChannelFacts()
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            isActive = true
            GFLiveLog.shared.appActive(true)
            GFLiveLog.note("app on screen")
            guard launched else { return } // the launch task runs the first check
            EPGSyncService.shared.syncIfDue()
            armTimer()
            refreshChannelFacts()
        case .background:
            isActive = false
            GFLiveLog.note("app left the screen")
            GFLiveLog.shared.appActive(false)
            sendLogInBackground()
            timer?.cancel()
            timer = nil
            submitBackgroundRefresh()
            submitImportTask(onPower: true)
        default:
            break
        }
    }

    /// The app left the screen: what the live log holds goes now, in the few seconds iOS gives for it.
    private func sendLogInBackground() {
        #if canImport(UIKit)
            let task = UIApplication.shared.beginBackgroundTask(withName: "gf.live-log")
            Task {
                await GFLiveLog.shared.flushAndWait()
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            }
        #else
            GFLiveLog.shared.flush()
        #endif
    }

    /// A refresh ended, however it ended: plan the next one and update the status line.
    func refreshFinished() {
        GuideStatus.shared.reload()
        GFLiveLog.shared.useGuideHost(enabledSourceURLs()) // sources loaded after launch
        #if os(iOS)
            GFGuidePushClient.reportIfNeeded() // a token that came before the guide sources were loaded
        #endif
        if isActive { armTimer() }
        submitBackgroundRefresh()
        GFShowReminders.rescheduleSoon() // the followed shows' airings may have moved
        refreshChannelFacts()
    }

    /// The server's channel facts for the game sheet's order (GFChannelFactsStore), with the app open only: due at
    /// most hourly, so the launch, the app coming back and each guide check ask, and a background wake never does.
    private func refreshChannelFacts() {
        guard isActive, let container else { return }
        GFChannelFactsStore.shared.refreshIfDue(container: container)
    }

    /// While the app is open, check again when the next check is due (at least a minute, at most an hour away).
    private func armTimer() {
        timer?.cancel()
        let delay = min(max(nextCheck().timeIntervalSinceNow, 60), 3600)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            EPGSyncService.shared.syncIfDue()
            self?.armTimer()
        }
    }

    #if !os(macOS)
        /// Registers both background tasks. Must run before the app finishes launching (`LumeApp.init`).
        nonisolated static func registerBackgroundTasks() {
            for id in [refreshTaskID, importTaskID] {
                BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
                    // Set at once: Apple may end the time before the main actor gets to the refresh.
                    task.expirationHandler = {
                        Logger.database.info("Guide: iOS ended the background time")
                        GFLiveLog.note("iOS ended the background time")
                        Task { @MainActor in
                            EPGSyncService.shared.cancelBackgroundRefresh()
                            GuideScheduler.shared.submitImportTask()
                        }
                    }
                    Task { @MainActor in await GuideScheduler.shared.runBackground(task) }
                }
            }
        }

        /// Each wake is in the diagnostic report (Georgs, 29 Oct: is the guide refreshed while the app is closed?).
        private func runBackground(_ task: BGTask) async {
            let kind = task is BGProcessingTask ? "overnight import" : "background refresh"
            Logger.database.info("Guide: iOS woke the app for its \(kind, privacy: .public)")
            UserDefaults.standard.set(Date(), forKey: GuideStatus.lastBackgroundKey)
            GFBackgroundRuns.begin() // the TV Guide settings list today's wakes (Georgs, 12 Nov)
            GFLiveLog.note("woken for the \(kind)")
            // a background refresh is short: the hour's changes only; the overnight import may take the whole guide
            let short = !(task is BGProcessingTask)
            if short { GuideRefresher.shortWakes += 1 }
            let finished = await EPGSyncService.shared.refreshIfDueAndWait()
            if short { GuideRefresher.shortWakes -= 1 }
            GFBackgroundRuns.finish(finished)
            let outcome = finished ? "done" : "not finished"
            Logger.database.info("Guide: \(kind, privacy: .public) \(outcome, privacy: .public)")
            submitBackgroundRefresh()
            if finished, task is BGProcessingTask { submitImportTask(onPower: true) }
            // the followed shows' reminders from the new guide, before iOS takes the time back
            if finished { await GFShowReminders.reschedule() }
            GFLiveLog.note("\(kind) \(outcome)")
            // the radio is on now: the wake's lines go with it, before iOS takes the time back (a few seconds at most)
            _ = await Self.within(seconds: 4) { await GFLiveLog.shared.flushAndWait(); return true }
            task.setTaskCompleted(success: finished)
        }

        /// The guide server's silent push after its hourly build (GFGuidePush): the guide is checked now, due or not
        /// (an unchanged guide costs one small answer). iOS gives about 30 seconds, so it hears back after 25 at most;
        /// a refresh still running then is finished in the longer idle time, as when a background refresh is cut short.
        func runPush() async -> Bool {
            guard GuideSettings.followServer else { return false } // the server's hours switched off: Lume's own
            let closed = !isActive
            Logger.database.info("Guide: the guide server's push woke the app")
            GFLiveLog.note("push arrived, app \(closed ? "closed" : "open")")
            if closed {
                UserDefaults.standard.set(Date(), forKey: GuideStatus.lastBackgroundKey)
                GFBackgroundRuns.begin(push: true)
            }
            serverAnnounced = true
            if closed { GuideRefresher.shortWakes += 1 } // a wake is short: the hour's changes only
            let finished = await Self.within(seconds: 25) { await EPGSyncService.shared.refreshIfDueAndWait() } == true
            serverAnnounced = false
            if closed { GuideRefresher.shortWakes -= 1 }
            if closed { GFBackgroundRuns.finish(finished) }
            Logger.database.info("Guide: push refresh \(finished ? "done" : "not finished", privacy: .public)")
            GFLiveLog.note("push refresh \(finished ? "done" : "not finished in 25 s")")
            if closed { _ = await Self.within(seconds: 3) { await GFLiveLog.shared.flushAndWait(); return true } }
            if !finished { submitImportTask() }
            submitBackgroundRefresh()
            return finished
        }

        /// `work`'s answer, or nil when it takes longer than `seconds` (the work itself goes on).
        private static func within(seconds: Double, _ work: @escaping @MainActor () async -> Bool) async -> Bool? {
            let once = GFAnswerOnce()
            return await withCheckedContinuation { continuation in
                Task { @MainActor in
                    let answer = await work()
                    if once.take() { continuation.resume(returning: answer) }
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(seconds))
                    if once.take() { continuation.resume(returning: nil) }
                }
            }
        }

        private func submitBackgroundRefresh() {
            let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
            request.earliestBeginDate = GuideClock.backgroundBeginDate(next: nextCheck(), now: Date())
            do {
                try BGTaskScheduler.shared.submit(request)
                let after = (request.earliestBeginDate ?? Date()).formatted(date: .omitted, time: .shortened)
                Logger.database.info("Guide: background refresh asked of iOS for after \(after, privacy: .public)")
            } catch {
                Logger.database.info("Guide background refresh not scheduled: \(error.localizedDescription, privacy: .public)")
            }
        }

        /// The longer background time Apple gives while the device is idle: to finish a refresh the short one cut off,
        /// or (`onPower`) to keep the guide current while the iPhone charges overnight, so it opens with today's
        /// programmes (Georgs, 9 Oct: a guide a day old took a minute to come in at launch).
        private func submitImportTask(onPower: Bool = false) {
            let request = BGProcessingTaskRequest(identifier: Self.importTaskID)
            request.requiresNetworkConnectivity = true
            if onPower {
                request.requiresExternalPower = true
                request.earliestBeginDate = GuideClock.backgroundBeginDate(next: nextCheck(), now: Date())
            }
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                Logger.database.info("Guide background import not scheduled: \(error.localizedDescription, privacy: .public)")
            }
        }
    #else
        nonisolated static func registerBackgroundTasks() {}
        private func submitBackgroundRefresh() {}
        private func submitImportTask(onPower _: Bool = false) {}
    #endif
}

/// Lets only the first of two racing answers through (GuideScheduler.within).
private final class GFAnswerOnce {
    private var taken = false

    func take() -> Bool {
        defer { taken = true }
        return !taken
    }
}
