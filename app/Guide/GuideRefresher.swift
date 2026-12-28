import Foundation
import OSLog
import SwiftData

/// One guide source's refresh for Lume GF: a conditional download, then an only-what-changed import that never
/// empties the stored guide. One instance serves one `EPGSyncManager.syncAllSources` run (all its sources).
nonisolated final class GuideRefresher {
    enum Failure: Error, Equatable {
        case incompleteFile
    }

    struct Outcome: Equatable {
        var claimedChannelIDs: Set<String>
        var summary: String
    }

    let container: ModelContainer
    let fetcher: GuideFetcher
    let states: GuideSourceStateStore
    let now: () -> Date
    /// Every channel of every playlist this run (EPGSyncManager): old programmes of other channels are orphans.
    var allChannelIDs: Set<String>?
    /// A stale guide's programmes on now are in, ahead of the rest of its file (EPGSyncManager tells the guide screens).
    var onNowReady: @Sendable () -> Void = {}
    /// Awaited between a file's download and its import (EPGSyncService, Lume 3.7): a background refresh waits there
    /// while video plays, holding no thread. A video that starts during the import still pauses it (GFGuidePause).
    var beforeImport: @Sendable () async -> Void = {}
    private var index: GuideStoredIndex?
    /// This refresh's timings, sent to the server when it ends however it ends (GFGuideReporter).
    private var timing: GFGuideTiming?
    /// False during a short background wake (the server's push, a background refresh: about 25 s), which a whole import
    /// never fits (15 Nov 2026: after the playlist's channels changed, every wake for hours downloaded the whole guide
    /// and was cut short). Such a wake then takes the server's hourly changes even when the channels changed; the
    /// whole import their new channels need waits for the app being open or the overnight import. A device too far
    /// behind for a change file takes the whole guide in such a wake anyway, as far as it gets (18 Nov). GuideScheduler
    /// counts the short wakes running (overlapping ones too: a push and a background refresh came together).
    nonisolated(unsafe) static var shortWakes = 0
    static var wholeImportAllowed: Bool {
        shortWakes == 0
    }

    init(container: ModelContainer, fetcher: GuideFetcher = GuideFetcher(), states: GuideSourceStateStore = .shared,
         now: @escaping () -> Date = { Date() }) {
        self.container = container
        self.fetcher = fetcher
        self.states = states
        self.now = now
    }

    /// `userAgent`: the source's playlist's own (Lume 3.6), nil for the usual one.
    func refresh(sourceID: UUID, url: String, userAgent: String? = nil, knownChannelIDs: Set<String>,
                 force: Bool) async throws -> Outcome {
        // one report per refresh, from the outermost call (the full-guide fallback calls this again)
        let reports = timing == nil
        if reports { timing = GFGuideTiming(kind: Self.wholeImportAllowed ? "app" : "wake") }
        defer {
            if reports, let timing {
                GFGuideReporter.send(timing, guideURL: url)
                self.timing = nil
            }
        }
        let state = states.state(for: sourceID)
        // A cleared store (storage cleanup, reinstall) must not trust "unchanged" for a guide that is gone.
        var probe = FetchDescriptor<EPGListing>()
        probe.fetchLimit = 1
        probe.propertiesToFetch = [\.id]
        let hasGuide = !((try? ModelContext(container).fetch(probe)) ?? []).isEmpty
        // Channels added since the last import may have programmes in a file the server calls unchanged: ask only
        // for the same channels.
        let channelsKey = GuideFingerprint.ofSet(knownChannelIDs)
        let sameChannels = state.mayAskUnchanged(channelsKey: channelsKey)
        let whole = Self.wholeImportAllowed // decided once: a wake's end must not change it halfway
        // a whole import owed (a short wake took a whole guide in as changes) asks for the whole guide once there is
        // time: a change file would clear the debt without dropping moved programmes
        let owed = whole && state.wholeImportOwed == true
        let conditional = !force && hasGuide && (sameChannels || !whole) && !owed
        // the server's change file since the build this device has (GuideDelta), when it still keeps one; else it
        // answers with the full guide. Asked by date alone: a change file's ETag is not the full guide's, so an ETag
        // kept from one would make the server send the full guide again instead of "unchanged".
        let since = conditional ? state.serverBuild.map { Int($0.timeIntervalSince1970) } : nil
        let answer: GuideFetcher.Result
        let asked = Date()
        do {
            answer = try await fetcher.fetch(urlString: since.map { GuideDelta.url(url, since: $0) } ?? url,
                                             etag: conditional && since == nil ? state.etag : nil,
                                             lastModified: conditional ? state.lastModified : nil,
                                             userAgent: userAgent)
        } catch {
            // iOS ending a background wake mid-download is no failure of the guide (it showed as "last check failed
            // (NSURLErrorDomain -999)")
            timing?.download = GFGuideTiming.ms(since: asked)
            if Task.isCancelled {
                timing?.why = "stopped"
                states.update(sourceID) { $0.lastAttempt = now() } // the usual 15 minutes before the next try
                throw CancellationError()
            }
            timing?.why = "error"
            let reason = Self.reason(error)
            states.update(sourceID) { $0.recordFailure(reason, at: now()) }
            let text = "Guide: download stopped after \(Self.seconds(since: asked)) s (\(reason))"
            Logger.database.info("\(text, privacy: .public)")
            throw error
        }
        let fetched = Self.seconds(since: asked)
        timing?.download = GFGuideTiming.ms(since: asked)
        Logger.database.info("Guide: \(Self.describe(answer), privacy: .public) in \(fetched, privacy: .public) s")
        switch answer {
        case .unchanged:
            timing?.path = "unchanged"
            timing?.finished = true
            states.update(sourceID) { $0.recordUnchanged(at: now()) }
            return Outcome(claimedChannelIDs: state.channelIDs.intersection(knownChannelIDs), summary: "unchanged")
        case let .file(file, etag, lastModified, serverBuild, isTemporary):
            defer { if isTemporary { try? FileManager.default.removeItem(at: file) } }
            await beforeImport()
            if Task.isCancelled {
                timing?.why = "stopped"
                throw CancellationError()
            }
            // the wait can take hours, and the system may clear `tmp` meanwhile: the stored guide stays as it is
            guard FileManager.default.fileExists(atPath: file.path) else {
                timing?.why = "incomplete"
                states.update(sourceID) { $0.recordFailure("guide file gone", at: now()) }
                throw Failure.incompleteFile
            }
            if let delta = GuideDelta.header(ofFileAt: file) {
                guard let since, delta.since == since else {
                    // a change file for another build than this device's: the full guide instead, asked once (a
                    // change file to a plain request too is the server's fault, not something to ask again)
                    Logger.database.info("Guide: change file for another build, asking for the full guide")
                    guard since != nil else {
                        states.update(sourceID) { $0.recordFailure("change file instead of the guide", at: now()) }
                        throw Failure.incompleteFile
                    }
                    return try await refresh(sourceID: sourceID, url: url, userAgent: userAgent,
                                             knownChannelIDs: knownChannelIDs,
                                             force: true)
                }
                // channels changed since the last whole import: their key stays the old one, so the whole import they
                // need still comes when there is time
                let removed = delta.removed.compactMap { gone in
                    XMLTVDate.parse(gone.start).map { GuideDiffPlanner.id(channelId: gone.channel, start: $0) }
                }
                return try applyChanges(removed: removed, file: file, sourceID: sourceID, state: state,
                                        knownChannelIDs: knownChannelIDs,
                                        channelsKey: sameChannels ? channelsKey : state.channelsKey, etag: etag,
                                        lastModified: lastModified, serverBuild: serverBuild,
                                        wholeImportOwed: !sameChannels, whole: whole)
            }
            // the whole guide (the server keeps no change file for a device more than 6 hours behind) goes in even in a
            // short wake, as far as the wake lasts: put off, it never came (18 Nov 2026: the iPhone 12 hours behind
            // after a night of wakes). What is on now goes in first (a stale guide), and the rest is saved every
            // batch (GuideListingApplier.wakeSaveThreshold), so the next wake goes on from there: what is stored and
            // the same is not written again.
            // the same file for the same channels: nothing to import (servers without ETag or Last-Modified)
            let fileHash = M3UClient.sha256Hex(ofFileAt: file)
            if hasGuide, state.isSameFile(hash: fileHash, channelsKey: channelsKey) {
                timing?.path = "same"
                timing?.finished = true
                states.update(sourceID) {
                    $0.recordSameFile(etag: etag, lastModified: lastModified, serverBuild: serverBuild, at: now())
                }
                return Outcome(claimedChannelIDs: state.channelIDs.intersection(knownChannelIDs), summary: "same file")
            }
            // In a short wake, not by reading the stored guide first: that alone took the whole wake (19-20 Nov 2026: the iPhone,
            // more than 6 hours behind, spent each wake's ~25 s reading its stored programmes and was cut off before
            // writing one, every wake for a day, until its guide ran out). A short wake takes the file in as changes:
            // what is on now first, then the rest, each programme by id, saved every batch, the same ones left alone, so
            // the next wake goes on from there. Moved programmes and dropped channels wait for the whole import, owed
            // until the app is open.
            if !whole {
                return try applyChanges(removed: [], file: file, sourceID: sourceID, state: state,
                                        knownChannelIDs: knownChannelIDs, channelsKey: state.channelsKey, etag: etag,
                                        lastModified: lastModified, serverBuild: serverBuild, wholeImportOwed: true,
                                        whole: whole,
                                        nowFirst: DateInterval(start: now(), duration: GuideDiffPlanner.nowFirstSpan))
            }
            timing?.path = "whole"
            let started = Date()
            let applier = GuideListingApplier(container: container)
            let at = now()
            if hasGuide {
                return try applyWhole(applier, file: file, sourceID: sourceID, state: state,
                                      knownChannelIDs: knownChannelIDs, channelsKey: channelsKey, etag: etag,
                                      lastModified: lastModified, serverBuild: serverBuild, fileHash: fileHash,
                                      whole: whole, started: started, at: at)
            }
            // a first import: nothing stored to compare with, so the planner's way (reading the empty store is free)
            let index: GuideStoredIndex
            if let read = self.index {
                index = read
            } else {
                index = readStored(applier, file: file, state: state, now: at)
                timing?.readStored = GFGuideTiming.ms(since: started)
                timing?.storedRows = index.rows.count
                if Task.isCancelled { // a partly read store is no index
                    timing?.why = "stopped"
                    throw CancellationError()
                }
                self.index = index
            }
            let applying = Date()
            // a stale stored guide (a phone not opened for a day, a first import): what is on now goes in first
            let mine = state.channelIDs.intersection(knownChannelIDs)
            let stale = GuideDiffPlanner.wantsNowFirst(stored: index.rows,
                                                       channels: mine.isEmpty ? knownChannelIDs : mine, now: at)
            let nowFirst = stale ? DateInterval(start: at, duration: GuideDiffPlanner.nowFirstSpan) : nil
            let nowReady = onNowReady
            let logged: () -> Void = {
                let took = Self.seconds(since: started)
                Logger.database.info("Guide: what is on now is in after \(took, privacy: .public) s")
                nowReady()
            }
            let result = applier.apply(fileURL: file, claimableChannels: knownChannelIDs, index: index, now: at,
                                       allChannels: allChannelIDs, nowFirst: nowFirst, onNowReady: logged,
                                       saveEvery: whole ? GuideListingApplier.saveThreshold
                                           : GuideListingApplier.wakeSaveThreshold)
            timing?.apply = GFGuideTiming.ms(since: applying)
            timing?.inserted = result.inserted
            timing?.updated = result.updated
            timing?.deleted = result.deleted
            timing?.finished = result.completed
            if !result.completed { timing?.why = Task.isCancelled ? "stopped" : "incomplete" }
            // a complete import counts even when a stop came at its very end: the next run must not do it again
            guard result.completed else {
                let why = Task.isCancelled ? "stopped" : "file not read to the end"
                let text = "Guide: import \(why) after \(Self.seconds(since: started)) s, \(result.inserted) in so far"
                Logger.database.info("\(text, privacy: .public)")
                if Task.isCancelled { throw CancellationError() }
                states.update(sourceID) { $0.recordFailure("guide file incomplete", at: now()) }
                throw Failure.incompleteFile
            }
            states.update(sourceID) {
                $0.recordImported(etag: etag, lastModified: lastModified, serverBuild: serverBuild,
                                  channelIDs: result.claimedChannels, at: now(), fileHash: fileHash,
                                  channelsKey: channelsKey)
            }
            let took = Self.seconds(since: started)
            return Outcome(claimedChannelIDs: result.claimedChannels,
                           summary: "+\(result.inserted) ~\(result.updated) -\(result.deleted) in \(took) s"
                               + (stale ? " (now first)" : ""))
        }
    }

    /// The server's change file (GuideDelta), or a whole guide in a short wake (`nowFirst`: what is on now goes in
    /// and shows first): only its programmes are written, the stored guide is not read.
    private func applyChanges(removed: [String], file: URL, sourceID: UUID, state: GuideSourceState,
                              knownChannelIDs: Set<String>, channelsKey: UInt64?, etag: String?, lastModified: String?,
                              serverBuild: Date?, wholeImportOwed: Bool, whole: Bool,
                              nowFirst: DateInterval? = nil) throws -> Outcome {
        let started = Date()
        timing?.path = nowFirst == nil ? "delta" : "patch"
        let applier = GuideListingApplier(container: container)
        let saveEvery = whole ? GuideListingApplier.saveThreshold : GuideListingApplier.wakeSaveThreshold
        var first = GuideListingApplier.Result()
        if let nowFirst {
            first = applier.applyChanges(fileURL: file, claimableChannels: knownChannelIDs, removed: [],
                                         window: nowFirst, saveEvery: saveEvery)
            if first.completed { onNowReady() }
        }
        var result = first.completed || nowFirst == nil
            ? applier.applyChanges(fileURL: file, claimableChannels: knownChannelIDs, removed: removed,
                                   saveEvery: saveEvery)
            : first
        if nowFirst != nil, first.completed { // the second pass found the first one's programmes the same
            result.inserted += first.inserted
            result.updated += first.updated
            result.claimedChannels.formUnion(first.claimedChannels)
        }
        timing?.apply = GFGuideTiming.ms(since: started)
        timing?.inserted = result.inserted
        timing?.updated = result.updated
        timing?.deleted = result.deleted
        timing?.finished = result.completed
        if !result.completed { timing?.why = Task.isCancelled ? "stopped" : "incomplete" }
        index = nil // read before this run's changes: no longer the stored guide
        guard result.completed else {
            let why = Task.isCancelled ? "stopped" : "file not read to the end"
            let text = "Guide: changes \(why) after \(Self.seconds(since: started)) s, \(result.inserted) in so far"
            Logger.database.info("\(text, privacy: .public)")
            if Task.isCancelled { throw CancellationError() }
            states.update(sourceID) { $0.recordFailure("guide file incomplete", at: now()) }
            throw Failure.incompleteFile
        }
        let claimed = state.channelIDs.intersection(knownChannelIDs).union(result.claimedChannels)
        states.update(sourceID) {
            $0.recordImported(etag: etag, lastModified: lastModified, serverBuild: serverBuild, channelIDs: claimed,
                              at: now(), fileHash: nil, channelsKey: channelsKey)
            if wholeImportOwed { $0.wholeImportOwed = true }
        }
        // a change file never names the programmes that simply ended (a whole import dropped them): those over for
        // a day go here, so the stored guide does not grow by an hour's programmes every hour. The server's guide
        // reaches back about 17 hours (14 Nov 2026: the 18:27 build starts at 01:00), and a whole import itself
        // drops what ended 12 hours ago and is no longer in the file, so a day keeps at least as much as a whole
        // import would.
        let cleared = GuideListingApplier(container: container)
            .deleteEnded(before: now().addingTimeInterval(-GuideListingApplier.clearBefore))
        let took = Self.seconds(since: started)
        return Outcome(claimedChannelIDs: claimed,
                       summary: "changes +\(result.inserted) ~\(result.updated) -\(result.deleted + cleared) in \(took) s")
    }

    /// A whole import onto a stored guide, without reading it first (GuideListingApplier.applyWhole): each programme
    /// goes in by id, saved every batch, then each channel drops what the file no longer has.
    private func applyWhole(_ applier: GuideListingApplier, file: URL, sourceID: UUID, state: GuideSourceState,
                            knownChannelIDs: Set<String>, channelsKey: UInt64, etag: String?, lastModified: String?,
                            serverBuild: Date?, fileHash: String?, whole: Bool, started: Date,
                            at: Date) throws -> Outcome {
        timing?.path = "sweep"
        clearLongOver(applier, file: file, state: state, now: at)
        timing?.readStored = GFGuideTiming.ms(since: started)
        if Task.isCancelled {
            timing?.why = "stopped"
            throw CancellationError()
        }
        let applying = Date()
        let mine = state.channelIDs.intersection(knownChannelIDs)
        let stale = applier.wantsNowFirst(channels: mine.isEmpty ? knownChannelIDs : mine, now: at)
        let nowReady = onNowReady
        let logged: () -> Void = {
            let took = Self.seconds(since: started)
            Logger.database.info("Guide: what is on now is in after \(took, privacy: .public) s")
            nowReady()
        }
        let result = applier.applyWhole(fileURL: file, claimableChannels: knownChannelIDs, now: at,
                                        allChannels: allChannelIDs,
                                        nowFirst: stale ? DateInterval(start: at, duration: GuideDiffPlanner.nowFirstSpan)
                                            : nil,
                                        onNowReady: logged,
                                        saveEvery: whole ? GuideListingApplier.saveThreshold
                                            : GuideListingApplier.wakeSaveThreshold)
        timing?.apply = GFGuideTiming.ms(since: applying)
        timing?.inserted = result.inserted
        timing?.updated = result.updated
        timing?.deleted = result.deleted
        timing?.finished = result.completed
        index = nil // written to: no longer the stored guide
        guard result.completed else {
            timing?.why = Task.isCancelled ? "stopped" : "incomplete"
            let why = Task.isCancelled ? "stopped" : "file not read to the end"
            let text = "Guide: import \(why) after \(Self.seconds(since: started)) s, \(result.inserted) in so far"
            Logger.database.info("\(text, privacy: .public)")
            if Task.isCancelled { throw CancellationError() }
            states.update(sourceID) { $0.recordFailure("guide file incomplete", at: now()) }
            throw Failure.incompleteFile
        }
        states.update(sourceID) {
            $0.recordImported(etag: etag, lastModified: lastModified, serverBuild: serverBuild,
                              channelIDs: result.claimedChannels, at: now(), fileHash: fileHash,
                              channelsKey: channelsKey)
        }
        let took = Self.seconds(since: started)
        return Outcome(claimedChannelIDs: result.claimedChannels,
                       summary: "+\(result.inserted) ~\(result.updated) -\(result.deleted) in \(took) s (no stored read)"
                           + (stale ? " (now first)" : ""))
    }

    /// A short wake got the whole guide: left for the app being open or the overnight import (`wholeImportDue`).

    /// The stored guide, read once per run and logged with its size (Lume's diagnostic report shows where the time
    /// goes). A source with no complete import for a day first clears the programmes long over: they ended before a
    /// day ago and before the new file's earliest programme, so nothing the file carries goes (its catch-up days stay).
    /// Another source's may go too; its next check then downloads and imports in full.
    private func readStored(_ applier: GuideListingApplier, file: URL, state: GuideSourceState,
                            now: Date) -> GuideStoredIndex {
        let started = Date()
        let removed = clearLongOver(applier, file: file, state: state, now: now)
        let index = GuideStoredIndex(rows: applier.loadStored())
        let took = Self.seconds(since: started)
        let text = "Guide: \(removed) long-over programmes removed, \(index.rows.count) read in \(took) s"
        Logger.database.info("\(text, privacy: .public)")
        return index
    }

    /// A source with no complete import for a day: the programmes long over go first (`readStored`).
    @discardableResult
    private func clearLongOver(_ applier: GuideListingApplier, file: URL, state: GuideSourceState, now: Date) -> Int {
        let behind = state.lastUpdate.map { now.timeIntervalSince($0) > GuideListingApplier.pruneAfter } ?? true
        guard behind, let earliest = GuideListingApplier.earliestStart(inFileAt: file) else { return 0 }
        let dayAgo = now.addingTimeInterval(-GuideListingApplier.clearBefore)
        let removed = applier.deleteEnded(before: min(earliest, dayAgo))
        if removed > 0 { states.forgetFiles() }
        return removed
    }

    private static func describe(_ answer: GuideFetcher.Result) -> String {
        switch answer {
        case .unchanged: return "unchanged"
        case let .file(file, _, _, _, _):
            let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return "new guide file, \(bytes / 1_000_000) MB"
        }
    }

    private static func seconds(since start: Date) -> String {
        String(format: "%.1f", Date().timeIntervalSince(start))
    }

    /// A source with nothing to download this time (all its channels are guided by an earlier source, or no channel
    /// has a guide yet) still counts as checked, so it never keeps the app "due".
    func recordSkipped(sourceID: UUID) {
        states.update(sourceID) { $0.recordUnchanged(at: now()) }
    }

    /// A Stalker portal's guide that did not come (Lume 3.3's portal sources skip this refresher): counts as a failed
    /// try, so the usual wait comes before the next one instead of the app staying "due"; a stopped one only waits.
    func recordPortalFailed(sourceID: UUID) {
        let cancelled = Task.isCancelled, at = now()
        states.update(sourceID) { state in
            if cancelled { state.lastAttempt = at } else { state.recordFailure("portal guide failed", at: at) }
        }
    }

    /// Credential-free reason (never a URL), like Lume's own guide logging.
    static func reason(_ error: Error) -> String {
        if let m3u = error as? M3UError { return m3u.logDescription }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }
}
