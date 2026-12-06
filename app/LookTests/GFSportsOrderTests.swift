import Foundation
@testable import Lume
import SwiftData
import Testing

/// The game sheet's channel order against a real store (Georgs, 6 Dec 2026: Sky Sports Main Event 4K sat near the
/// bottom of about 30 channels for Spurs v Arsenal). Lume's own order put a fuller guide listing first, whatever its
/// language, picture or whether it was still on air at kick-off.
@MainActor
struct GFSportsOrderTests {
    private let kickoff = Date(timeIntervalSince1970: 1_796_574_600) // 6 Dec 2026, 16:30 UTC
    private let leagueId = "espn:soccer/eng.1"

    private func team(_ id: String, _ name: String, short: String, abbr: String) -> SportsTeam {
        SportsTeam(leagueId: leagueId, teamId: id, name: name, shortName: short, abbreviation: abbr)
    }

    private func spursArsenal() -> SportsFixture {
        SportsFixture(
            id: "spurs-arsenal",
            leagueId: leagueId,
            leagueName: "Premier League",
            leagueAbbreviation: "EPL",
            startDate: kickoff,
            status: SportsFixtureStatus(state: .inProgress),
            home: SportsCompetitor(team: team("367", "Tottenham Hotspur", short: "Tottenham", abbr: "TOT")),
            away: SportsCompetitor(team: team("359", "Arsenal", short: "Arsenal", abbr: "ARS"))
        )
    }

    /// On disk, as Lume's resolver tests do: the candidate fetch's partial properties only behave as shipped in SQLite.
    private func makeContainer() throws -> ModelContainer {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("catalog.store")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let config = ModelConfiguration(schema: OnDiskCatalogStore.catalogSchema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: OnDiskCatalogStore.catalogSchema, configurations: [config])
    }

    private func insertChannel(
        _ name: String, epg: String, category: String, into context: ModelContext, playlist: UUID,
        streamId: Int = Int.random(in: 1 ... 1_000_000)
    ) {
        let categoryModel = Lume.Category(apiId: epg, name: category, parentId: 0, typeRaw: "live")
        context.insert(categoryModel)
        context.insert(LiveStream(
            id: "\(playlist.uuidString)-live-\(epg)",
            streamId: streamId,
            name: name,
            epgChannelId: epg,
            categoryId: categoryModel.id
        ))
    }

    private func insertListing(
        on channel: String, title: String, subtitle: String = "", minutesBefore: Double, hours: Double,
        into context: ModelContext
    ) {
        let start = kickoff.addingTimeInterval(-minutesBefore * 60)
        context.insert(EPGListing(
            id: "\(channel)-\(Int(start.timeIntervalSince1970))",
            channelId: channel,
            title: title,
            listingDescription: "",
            start: start,
            end: start.addingTimeInterval(hours * 3600),
            subtitle: subtitle,
            category: "Sport"
        ))
    }

    @Test func `English 4K first, a foreign feed after the English ones, an ended build-up show last`() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let playlist = UUID()
        // The listing names the teams in its title only (Lume scored it 4) and starts with the build-up.
        insertChannel("Sky Sports Main Event 4K", epg: "ssme4k", category: "🇬🇧 UK | Sports 4K", into: context,
                      playlist: playlist)
        insertListing(on: "ssme4k", title: "Live: Tottenham Hotspur v Arsenal", minutesBefore: 30, hours: 3,
                      into: context)
        // The server's event channel: full names in the title, "English commentary · … · 1080p" below.
        insertChannel("EV| Tottenham Hotspur v Arsenal", epg: "ev1", category: "Live Now", into: context,
                      playlist: playlist)
        insertListing(on: "ev1", title: "Tottenham Hotspur v Arsenal",
                      subtitle: "English commentary · Sky Sports · 1080p", minutesBefore: 0, hours: 2, into: context)
        // An Arabic feed with the teams in its sub-title (Lume scored it 6, starting right at kick-off).
        insertChannel("beIN Sports 1", epg: "bein1", category: "AR | Sports", into: context, playlist: playlist)
        insertListing(on: "bein1", title: "Premier League", subtitle: "Tottenham Hotspur v Arsenal", minutesBefore: 0,
                      hours: 2, into: context)
        // A build-up show naming the teams everywhere (Lume scored it 10) that ends at kick-off.
        insertChannel("Sky Sports Premier League HD", epg: "sspl", category: "🇬🇧 UK | Sports", into: context,
                      playlist: playlist)
        insertListing(on: "sspl", title: "Tottenham Hotspur v Arsenal: Build-up", subtitle: "Tottenham v Arsenal",
                      minutesBefore: 90, hours: 1.5, into: context)
        try context.save()

        let fixture = spursArsenal()
        let result = await SportsChannelResolver.resolve(
            container: container, fixtures: [fixture], now: kickoff, cache: SportsChannelResolver.ResolveCache()
        )
        let channels = try #require(result[fixture.id])

        #expect(channels.map(\.stream.name) == [
            "Sky Sports Main Event 4K", "EV| Tottenham Hotspur v Arsenal", "beIN Sports 1",
            "Sky Sports Premier League HD"
        ])
        #expect(channels.allSatisfy { $0.source == .epgTitleSubtitle })
        #expect(channels.allSatisfy { !$0.isConfident }, "four channels share the strongest tier")
        #expect(channels[0].gfFacts == GFSportsChannelFacts(
            onAirAtStart: true, language: 1, picture: 4, namedBroadcaster: false
        ))
        #expect(channels[1].gfFacts?.picture == 3, "the guide line's 1080p counts")
        #expect(channels[2].gfFacts?.language == -1)
        #expect(channels[3].gfFacts?.onAirAtStart == false)
    }

    @Test func `the server's measurements outrank the names, a dead 4K channel last and an untagged 2160p one first`(
    ) async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let playlist = UUID()
        let channels: [(name: String, epg: String, streamId: Int)] = [
            ("Sky Sports Premier League 4K", "sspl4k", 9_000_001),
            ("Sky Sports Main Event HD", "ssmehd", 9_000_002),
            ("Sky Sports Main Event", "ssme", 9_000_003),
            ("Sky Sports Football", "ssf", 9_000_004)
        ]
        for channel in channels {
            insertChannel(channel.name, epg: channel.epg, category: "🇬🇧 UK | Sports", into: context,
                          playlist: playlist, streamId: channel.streamId)
            insertListing(on: channel.epg, title: "Live: Tottenham Hotspur v Arsenal", minutesBefore: 30, hours: 3,
                          into: context)
        }
        try context.save()
        GFChannelFactsStore.shared.install([
            9_000_001: GFServerChannelFacts(lang: "en", height: 2160, fps: 50, ok: false, rank: 1, country: "GB"),
            9_000_002: GFServerChannelFacts(lang: "en", height: 1080, fps: 50, ok: true, rank: 2, country: "GB"),
            9_000_003: GFServerChannelFacts(lang: "en", height: 2160, fps: 50, ok: true, rank: 3, country: "GB")
            // Sky Sports Football: not measured, so its name and category decide
        ], for: playlist)

        let fixture = spursArsenal()
        let result = await SportsChannelResolver.resolve(
            container: container, fixtures: [fixture], now: kickoff, cache: SportsChannelResolver.ResolveCache()
        )
        let resolved = try #require(result[fixture.id])

        #expect(resolved.map(\.stream.name) == [
            "Sky Sports Main Event", "Sky Sports Main Event HD", "Sky Sports Football", "Sky Sports Premier League 4K"
        ])
        #expect(resolved[0].gfFacts?.picture == 4, "measured 2160 lines, though the name says nothing")
        #expect(resolved[3].gfFacts?.dead == true)
        #expect(resolved[2].gfFacts?.rank == nil)
    }

    @Test func `a channel's match listing wins over its own build-up show`() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        insertChannel("Sky Sports Premier League", epg: "sspl", category: "🇬🇧 UK | Sports", into: context,
                      playlist: UUID())
        insertListing(on: "sspl", title: "Tottenham Hotspur v Arsenal: Build-up", subtitle: "Tottenham v Arsenal",
                      minutesBefore: 90, hours: 1.5, into: context)
        insertListing(on: "sspl", title: "Live: Tottenham Hotspur v Arsenal", minutesBefore: 0, hours: 2, into: context)
        try context.save()

        let fixture = spursArsenal()
        let result = await SportsChannelResolver.resolve(
            container: container, fixtures: [fixture], now: kickoff, cache: SportsChannelResolver.ResolveCache()
        )
        let channel = try #require(result[fixture.id]?.first)

        #expect(channel.matchedTitle == "Live: Tottenham Hotspur v Arsenal")
        #expect(channel.gfFacts?.onAirAtStart == true)
        #expect(channel.isConfident)
    }
}
