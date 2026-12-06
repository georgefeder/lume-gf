import Foundation
import SwiftData

/// Lume GF's side of the game sheet's channel order (Georgs, 6 Dec 2026: Sky Sports Main Event 4K near the bottom of
/// about 30 channels for Spurs v Arsenal; patches/0062-sports-order.patch wires it into Lume's resolver). The rules
/// are in LookCore (`GFSportsChannelOrder`, `GFSportsLanguage`, `GFSportsBroadcast`); this reads what they need from
/// Lume's catalog and guide.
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
    /// ("· 1080p"); `onAir` is false for a programme that ends before the start.
    static func gfFacts(
        for channel: Channel,
        headline: String?,
        onAir: Bool,
        fixture: SportsFixture
    ) -> GFSportsChannelFacts {
        let channelLanguage = GFSportsLanguage.ofChannel(name: channel.summary.name, category: channel.categoryName)
        let texts = [channel.summary.name] + (headline.map { [$0] } ?? [])
        let qualities = texts.compactMap { ChannelQuality.parse($0).quality }
        return GFSportsChannelFacts(
            onAirAtStart: onAir,
            language: GFSportsLanguage.verdict(programme: headline, channelVerdict: channelLanguage),
            picture: qualities.max().map(gfPictureRank) ?? 1,
            namedBroadcaster: GFSportsBroadcast.named(fixture.broadcasters, in: channel.summary.name)
        )
    }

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
