import Foundation
@testable import Lume
import SwiftData
import Testing

struct GuideListingApplierTests {
    let now = Date(timeIntervalSince1970: 1_790_640_000)

    func rows(_ container: ModelContainer) throws -> [EPGListing] {
        try ModelContext(container).fetch(FetchDescriptor<EPGListing>(sortBy: [SortDescriptor(\.start)]))
    }

    func apply(_ file: URL, _ container: ModelContainer, _ index: GuideStoredIndex, channels: Set<String> = ["c1"],
               shouldStop: @escaping () -> Bool = { false }) -> GuideListingApplier.Result {
        GuideListingApplier(container: container)
            .apply(fileURL: file, claimableChannels: channels, index: index, now: now, shouldStop: shouldStop)
    }

    @Test func `the same guide twice writes nothing the second time`() throws {
        let container = try makeTestContainer()
        let file = try writeGuideFile(hourly("c1", from: now, count: 4))
        let index = GuideStoredIndex(rows: GuideListingApplier(container: container).loadStored())
        let first = apply(file, container, index)
        let second = apply(file, container, index)
        #expect(first.inserted == 4 && first.completed)
        #expect(second.inserted == 0 && second.updated == 0 && second.deleted == 0 && second.completed)
        #expect(try rows(container).count == 4)
    }

    @Test func `a changed title is updated in place`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 2)), container, index)
        let result = apply(try writeGuideFile(hourly("c1", from: now, count: 2, title: "Changed")), container, index)
        #expect(result.updated == 2 && result.inserted == 0)
        #expect(try rows(container).map(\.title) == ["Changed 0", "Changed 1"])
    }

    @Test func `the hourly shift adds the new hour and keeps the past one`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        _ = apply(try writeGuideFile(hourly("c1", from: now.addingTimeInterval(-3600), count: 3)), container, index)
        let result = apply(try writeGuideFile(hourly("c1", from: now, count: 3)), container, index)
        #expect(result.deleted == 0)
        #expect(try rows(container).count == 4)
    }

    @Test func `a programme gone from the covered span is removed`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        let three = hourly("c1", from: now, count: 3)
        _ = apply(try writeGuideFile(three), container, index)
        let result = apply(try writeGuideFile([three[0], three[2]]), container, index)
        #expect(result.deleted == 1)
        #expect(try rows(container).map(\.title) == ["Show 0", "Show 2"])
    }

    @Test func `a cut-off file adds what it has and deletes nothing`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 3)), container, index)
        let result = apply(try writeGuideFile(hourly("c1", from: now.addingTimeInterval(7200), count: 4), cut: true),
                           container, index)
        #expect(!result.completed && result.deleted == 0)
        #expect(try rows(container).count >= 3)
    }

    @Test func `old programmes are cleared out`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        let earlier = now.addingTimeInterval(-15 * 3600) // imported back when these were current
        _ = GuideListingApplier(container: container).apply(
            fileURL: try writeGuideFile(hourly("c1", from: earlier, count: 2)), claimableChannels: ["c1"],
            index: index, now: earlier)
        let result = apply(try writeGuideFile(hourly("c1", from: now, count: 1)), container, index)
        #expect(result.deleted == 2)
        #expect(try rows(container).count == 1)
    }

    @Test func `programmes long over go before an import, whether or not the last one finished`() throws {
        let container = try makeTestContainer()
        let applier = GuideListingApplier(container: container)
        let index = GuideStoredIndex(rows: [:])
        // one-hour programmes that ended 400 days, 30 h, 25 h and 20 h ago, and one on now; each put in as current
        for (channel, endedHoursAgo) in [("old", 9600.0), ("c30", 30), ("c25", 25), ("c20", 20), ("now", -1)] {
            let start = now.addingTimeInterval(-(endedHoursAgo + 1) * 3600)
            _ = applier.apply(fileURL: try writeGuideFile(hourly(channel, from: start, count: 1)),
                              claimableChannels: [channel], index: index, now: start)
        }
        let cutoff = now.addingTimeInterval(-GuideListingApplier.pruneAfter)
        #expect(applier.deleteEnded(before: cutoff) == 3)
        #expect(Set(try rows(container).map(\.channelId)) == ["c20", "now"])
        #expect(applier.deleteEnded(before: cutoff) == 0)
    }

    @Test func `a guide file's earliest programme is found without parsing it`() throws {
        let earlier = now.addingTimeInterval(-7200)
        let file = try writeGuideFile(hourly("c1", from: now, count: 3) + hourly("c2", from: earlier, count: 1))
        #expect(GuideListingApplier.earliestStart(inFileAt: file) == earlier)
        #expect(GuideListingApplier.earliestStart(inFileAt: try writeGuideFile([])) == nil)
    }

    @Test func `a full-size guide imports, a stopped import resumes, and a rerun writes nothing`() throws {
        let container = try makeTestContainer()
        let programmes = (0 ..< 3000).flatMap { hourly("ch\($0)", from: now, count: 5) } // 15,000
        let file = try writeGuideFile(programmes)
        let channels = Set((0 ..< 3000).map { "ch\($0)" })
        let index = GuideStoredIndex(rows: GuideListingApplier(container: container).loadStored())
        let stopped = apply(file, container, index, channels: channels, shouldStop: { true })
        #expect(!stopped.completed && stopped.inserted == 2000 && stopped.deleted == 0)
        let resumed = apply(file, container, index, channels: channels)
        #expect(resumed.completed && resumed.inserted == 13000)
        let again = apply(file, container, index, channels: channels)
        #expect(again.inserted == 0 && again.updated == 0 && again.deleted == 0)
        let fresh = GuideListingApplier(container: container).loadStored()
        #expect(fresh.count == 15000 && fresh == index.rows)
    }

    @Test func `a stale guide takes what is on now first, then the rest`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        let file = try writeGuideFile(hourly("c1", from: now.addingTimeInterval(-2 * 3600), count: 10)) // -2 h to +8 h
        var savedAtNowReady = -1
        let result = GuideListingApplier(container: container).apply(
            fileURL: file, claimableChannels: ["c1"], index: index, now: now,
            nowFirst: DateInterval(start: now, duration: 4 * 3600),
            onNowReady: { savedAtNowReady = (try? rows(container).count) ?? -1 }
        )
        #expect(savedAtNowReady == 4) // on now and the next hours, saved before the rest of the file
        #expect(result.completed && result.inserted == 10 && result.updated == 0)
        #expect(try rows(container).count == 10)
        #expect(index.rows == GuideListingApplier(container: container).loadStored())
    }

    @Test func `a whole guide taken in as changes: a window first, a stopped one goes on, the same left alone`() throws {
        let container = try makeTestContainer()
        let applier = GuideListingApplier(container: container)
        let programmes = (0 ..< 1000).flatMap { hourly("ch\($0)", from: now.addingTimeInterval(-2 * 3600), count: 10) }
        let file = try writeGuideFile(programmes) // 10,000: -2 h to +8 h on each channel
        let channels = Set((0 ..< 1000).map { "ch\($0)" })
        let window = DateInterval(start: now, duration: 4 * 3600)
        let onNow = applier.applyChanges(fileURL: file, claimableChannels: channels, removed: [], window: window,
                                         shouldStop: { false })
        #expect(onNow.completed && onNow.inserted == 4000 && onNow.updated == 0)
        let stopped = applier.applyChanges(fileURL: file, claimableChannels: channels, removed: [],
                                           saveEvery: GuideListingApplier.wakeSaveThreshold, shouldStop: { true })
        #expect(!stopped.completed && stopped.inserted + stopped.updated <= 2000)
        let rest = applier.applyChanges(fileURL: file, claimableChannels: channels, removed: [], shouldStop: { false })
        #expect(rest.completed && rest.updated == 0 && stopped.inserted + rest.inserted == 6000)
        #expect(try rows(container).count == 10000)
        let changed = try writeGuideFile(hourly("ch0", from: now, count: 1, title: "Changed"))
        let again = applier.applyChanges(fileURL: changed, claimableChannels: channels, removed: [],
                                         shouldStop: { false })
        #expect(again.updated == 1 && again.inserted == 0 && again.claimedChannels == ["ch0"])
    }

    /// A new context takes over every 2,000 programmes, so what one wrote has to be found by the next.
    @Test func `an import that changes contexts on the way ends the same`() throws {
        let container = try makeTestContainer()
        var applier = GuideListingApplier(container: container)
        applier.contextRows = 2000
        let programmes = (0 ..< 1000).flatMap { hourly("ch\($0)", from: now, count: 7) }
        let channels = Set((0 ..< 1000).map { "ch\($0)" })
        let file = try writeGuideFile(programmes) // 7,000
        let first = applier.applyChanges(fileURL: file, claimableChannels: channels, removed: [],
                                         shouldStop: { false })
        #expect(first.completed && first.inserted == 7000 && first.updated == 0)
        // read again it changes nothing, and with one title new only that one
        var changed = programmes
        changed[6999].title = "Changed"
        let again = applier.applyChanges(fileURL: try writeGuideFile(changed), claimableChannels: channels,
                                         removed: [GuideDiffPlanner.id(channelId: "ch0", start: now)],
                                         shouldStop: { false })
        #expect(again.completed && again.inserted == 0 && again.updated == 1 && again.deleted == 1)
        let titles = try rows(container).map(\.title)
        #expect(titles.count == 6999 && titles.count(where: { $0 == "Changed" }) == 1)
    }

    @Test func `the stored guide is read whole in small pages`() throws {
        let container = try makeTestContainer()
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 5)), container, GuideStoredIndex(rows: [:]))
        var applier = GuideListingApplier(container: container)
        applier.pageSize = 2
        let stored = applier.loadStored()
        #expect(stored.count == 5)
        #expect(Set(stored.keys) == Set(try rows(container).map(\.id)))
    }

    @Test func `the index keeps up with a file's changes and deletions`() throws {
        let container = try makeTestContainer()
        let index = GuideStoredIndex(rows: [:])
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 3)), container, index)
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 2, title: "New")), container, index)
        #expect(index.rows.count == 2)
        #expect(index.rows == GuideListingApplier(container: container).loadStored())
    }
    /// Stored on c1: 20 h ago (long over), 3 h ago, then hourly from 1 h ago to 3 h on; one long-over programme of a
    /// channel no playlist has any more. The new file has c1 from now: the 2 h one gone, a new one at 4 h.
    func sweepSetup() throws -> (ModelContainer, URL) {
        let container = try makeTestContainer()
        let five = hourly("c1", from: now.addingTimeInterval(-3600), count: 5)
        let old = hourly("c1", from: now.addingTimeInterval(-20 * 3600), count: 1)
        let past = hourly("c1", from: now.addingTimeInterval(-3 * 3600), count: 1)
        let orphan = hourly("gone", from: now.addingTimeInterval(-20 * 3600), count: 1)
        _ = apply(try writeGuideFile(five + old + past + orphan), container, GuideStoredIndex(rows: [:]),
                  channels: ["c1", "gone"])
        let file = try writeGuideFile([five[1], five[2], five[4]]
            + hourly("c1", from: now.addingTimeInterval(4 * 3600), count: 1, title: "New"))
        return (container, file)
    }

    @Test func `a whole guide without the stored read: gone ones within the span and orphans go, the past stays`() throws {
        let (container, file) = try sweepSetup()
        let result = GuideListingApplier(container: container)
            .applyWhole(fileURL: file, claimableChannels: ["c1"], now: now, allChannels: ["c1"], shouldStop: { false })
        #expect(result.completed && result.claimedChannels == ["c1"])
        #expect(result.inserted == 1 && result.updated == 0 && result.deleted == 3) // 2 h on, 20 h ago, the orphan
        #expect(try rows(container).map(\.title) == ["Show 0", "Show 0", "Show 1", "Show 2", "Show 4", "New 0"])
    }

    @Test func `a whole guide without the stored read deletes nothing when stopped, and finishes the next time`() throws {
        let (container, file) = try sweepSetup()
        let applier = GuideListingApplier(container: container)
        let stopped = applier.applyWhole(fileURL: file, claimableChannels: ["c1"], now: now, allChannels: ["c1"],
                                         shouldStop: { true })
        #expect(!stopped.completed && stopped.deleted == 0)
        #expect(try rows(container).count == 9)
        let rest = applier.applyWhole(fileURL: file, claimableChannels: ["c1"], now: now, allChannels: ["c1"],
                                      shouldStop: { false })
        #expect(rest.completed && rest.deleted == 3 && rest.updated == 0)
        #expect(try rows(container).count == 6)
    }

    @Test func `a stale guide is told from one count of what is on now`() throws {
        let container = try makeTestContainer()
        _ = apply(try writeGuideFile(hourly("c1", from: now, count: 2)), container, GuideStoredIndex(rows: [:]),
                  channels: ["c1", "c2"])
        let applier = GuideListingApplier(container: container)
        #expect(!applier.wantsNowFirst(channels: ["c1"], now: now))
        #expect(applier.wantsNowFirst(channels: ["c1", "c2", "c3"], now: now))
        #expect(applier.wantsNowFirst(channels: ["c1"], now: now.addingTimeInterval(5 * 3600)))
    }
}
