import Foundation
import SwiftData

/// Lume GF's side of the game sheet's channel order (Georgs, 6 Dec 2026: Sky Sports Main Event 4K near the bottom of
/// about 30 channels for Spurs v Arsenal; patches/0062-sports-order.patch wires it into Lume's resolver, and
/// 0063-channel-facts.patch the server's measurements). The rules are in LookCore (`GFSportsChannelOrder`,
/// `GFSportsLanguage`, `GFSportsBroadcast`, `GFServerChannelFacts`); this reads what they need from Lume's catalog and
/// guide and from `GFChannelFactsStore`.
nonisolated extension SportsChannelResolver {
    /// Every live category's name by its id (a channel's `categoryId`), fetched once per resolve: the name often says
    /// the country ("🇬🇧 UK | Sports", "AR | beIN").
    static func liveCategoryNames(context: ModelContext) -> [String: String] {
        // The literal, as Lume's own live-category queries write it: `CategoryType` is main-actor code.
        var descriptor = FetchDescriptor<Category>(predicate: #Predicate { $0.typeRaw == "live" })
        descriptor.propertiesToFetch = [\.id, \.name]
        let categories = (try? context.fetch(descriptor)) ?? []
        return Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// What the sheet orders a tier by for one matched channel. `headline` is the matched programme's title and
    /// sub-title, which win over the channel's name for the language ("English commentary") and add to its picture
    /// ("· 1080p"); `onAir` is false for a programme that ends before the start. What the server measured
    /// (`GFChannelFactsStore`, build 154) replaces the name's and the guide line's claims where it has a value: the
    /// language after a guide line that states one, the picture, the frame rate, a dead stream, its place.
    static func gfFacts(
        for channel: Channel,
        headline: String?,
        onAir: Bool,
        fixture: SportsFixture
    ) -> GFSportsChannelFacts {
        let server = channel.streamId.flatMap {
            GFChannelFactsStore.shared.facts(playlistID: channel.playlistID, streamId: $0)
        }
        let channelLanguage = GFSportsLanguage.ofChannel(name: channel.summary.name, category: channel.categoryName)
        let texts = [channel.summary.name] + (headline.map { [$0] } ?? [])
        let qualities = texts.compactMap { ChannelQuality.parse($0).quality }
        return GFSportsChannelFacts(
            onAirAtStart: onAir,
            language: GFSportsLanguage.verdict(
                programme: headline,
                server: GFSportsLanguage.ofServerCode(server?.lang),
                channelVerdict: channelLanguage
            ),
            picture: qualities.max().map(gfPictureRank) ?? 1,
            namedBroadcaster: GFSportsBroadcast.named(fixture.broadcasters, in: channel.summary.name)
        ).measured(by: server, region: gfRegion)
    }

    /// The device's region ("GB"): among English feeds, the home country's first.
    static let gfRegion: String? = Locale.current.region?.identifier

    /// `GFSportsChannelFacts.picture` for a quality a name or guide line states; 1 is kept for "not said", so an
    /// untagged channel sits above one that says SD.
    static func gfPictureRank(_ quality: ChannelQuality) -> Int {
        switch quality {
        case .uhd: 4
        case .fhd: 3
        case .hd: 2
        case .sd: 0
        }
    }
}
