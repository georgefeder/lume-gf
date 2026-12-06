import Foundation
@testable import LookCore
import Testing

/// A game sheet's channels inside one match tier: on air at the start, English, the best picture, a named broadcaster
/// (Georgs, 6 Dec 2026: Sky Sports Main Event 4K sat near the bottom of about 30 channels for Spurs v Arsenal).
struct GFSportsChannelOrderTests {
    private static let lexicon = GFSearchLexicon(languages: ["en", "lv", "uk", "ru"])

    private func facts(
        onAir: Bool = true, language: Int = 0, picture: Int = 1, broadcaster: Bool = false
    ) -> GFSportsChannelFacts {
        GFSportsChannelFacts(onAirAtStart: onAir, language: language, picture: picture, namedBroadcaster: broadcaster)
    }

    private func language(_ name: String, category: String? = nil) -> Int {
        GFSportsLanguage.ofChannel(name: name, category: category, lexicon: Self.lexicon)
    }

    private func programme(_ text: String) -> Int? {
        GFSportsLanguage.ofProgramme(text, lexicon: Self.lexicon)
    }

    // MARK: - Order

    @Test func `on air at the start, then English, then the picture, then a named broadcaster`() {
        #expect(GFSportsChannelOrder.precedes(facts(onAir: true), facts(onAir: false, language: 1, picture: 4)) == true)
        #expect(GFSportsChannelOrder.precedes(facts(language: 1, picture: 2), facts(language: 0, picture: 4)) == true)
        #expect(GFSportsChannelOrder.precedes(facts(language: 0), facts(language: -1, picture: 4)) == true)
        #expect(GFSportsChannelOrder.precedes(facts(picture: 4), facts(picture: 3, broadcaster: true)) == true)
        #expect(GFSportsChannelOrder.precedes(facts(broadcaster: true), facts()) == true)
        #expect(GFSportsChannelOrder.precedes(facts(), facts()) == nil)
    }

    @Test func `Spurs v Arsenal puts the English 4K channel first and the build-up show last`() {
        let channels: [(String, GFSportsChannelFacts)] = [
            ("build-up show ending at kick-off", facts(onAir: false, language: 1, picture: 4)),
            ("foreign 4K feed", facts(language: -1, picture: 4)),
            ("unknown feed", facts()),
            ("English event channel 1080p", facts(language: 1, picture: 3)),
            ("Sky Sports Main Event 4K", facts(language: 1, picture: 4)),
            ("NBC HD", facts(language: 1, picture: 2, broadcaster: true))
        ]
        let sorted = channels.sorted { GFSportsChannelOrder.precedes($0.1, $1.1) ?? false }.map(\.0)
        #expect(sorted == [
            "Sky Sports Main Event 4K", "English event channel 1080p", "NBC HD", "unknown feed", "foreign 4K feed",
            "build-up show ending at kick-off"
        ])
    }

    // MARK: - Channel and category names

    @Test func `a code or a flag the name starts with tells the language`() {
        #expect(language("UK: Sky Sports Main Event 4K") == 1)
        #expect(language("|UK| Sky Sports Premier League") == 1)
        #expect(language("🇬🇧 Sky Sports Main Event") == 1)
        #expect(language("\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F} TNT Sports 1") == 1)
        #expect(language("US: NBC") == 1)
        #expect(language("AR | beIN Sports 1") == -1)
        #expect(language("DE: Sky Sport Bundesliga 1") == -1)
        #expect(language("PL | Canal+ Sport") == -1)
    }

    @Test func `brackets, language words and country names tell it too`() {
        #expect(language("beIN Sports 1 (Arabic)") == -1)
        #expect(language("beIN Sports 1 [EN]") == 1)
        #expect(language("beIN Sports English") == 1)
        #expect(language("Eurosport 1 German") == -1)
        #expect(language("NBA TV Canada") == 1)
        #expect(language("Sky Sport Austria") == -1)
    }

    @Test func `a name that says nothing falls back to its category, then unknown`() {
        #expect(language("Sky Sports Main Event 4K") == 0)
        #expect(language("Sky Sports Main Event 4K", category: "🇬🇧 UK | SPORTS 4K") == 1)
        #expect(language("Sky Sports Main Event 4K", category: "SPORTS | UK") == 1)
        #expect(language("Polsat Sport", category: "PL | SPORT") == -1)
        #expect(language("EV| Tottenham Hotspur v Arsenal", category: "Live Now") == 0)
        #expect(language("IN: Star Sports 1") == 0)
    }

    @Test func `a competition's name is not a language`() {
        #expect(language("English Premier League 1") == 0)
        #expect(language("French Open Court 1") == 0)
        #expect(language("UK Premier Sports 1") == 1)
    }

    @Test func `flags of two countries say nothing`() {
        #expect(GFSportsLanguage.flagCountries("🇫🇷🇬🇧 Multi") == ["fr", "gb"])
        #expect(language("🇫🇷🇬🇧 Multi") == 0)
    }

    // MARK: - Guide lines

    @Test func `a guide line counts only when it speaks of the sound`() {
        #expect(programme("English commentary · Sky Sports · 1080p") == 1)
        #expect(programme("Arabic commentary · beIN · 1080p") == -1)
        #expect(programme("Commentary in Spanish") == -1)
        #expect(programme("Premier League (English)") == 1)
        #expect(programme("NBA: Heat at Thunder [ENG]") == 1)
        #expect(programme("ENG audio") == 1)
    }

    @Test func `countries and languages in a title are not the commentary`() {
        #expect(programme("Live: Tottenham Hotspur v Arsenal") == nil)
        #expect(programme("French Open: Men's Final") == nil)
        #expect(programme("Turkish Airlines EuroLeague: Real Madrid v Fenerbahce") == nil)
        #expect(programme("ENG v AUS: 1st Test, Day 1") == nil)
        #expect(programme("German Grand Prix") == nil)
        // Words that are also country codes: Norway, Tuvalu, Sudan
        #expect(programme("No commentary") == nil)
        #expect(programme("TV feed") == nil)
        #expect(programme("SD feed") == nil)
    }

    @Test func `picture tags and common words in brackets are not countries`() {
        #expect(language("Sky Sports Premier League (SD)") == 0)
        #expect(language("Sky Sports Premier League (SD)", category: "🇬🇧 UK | Sports") == 1)
        #expect(language("Sky Sports Racing (TV)") == 0)
        #expect(language("Sky Sport Uno (IT)") == -1)
    }

    @Test func `the guide line wins over the channel's own name`() {
        #expect(GFSportsLanguage.verdict(programme: "Arabic commentary", channelVerdict: 1) == -1)
        #expect(GFSportsLanguage.verdict(programme: "Live: Spurs v Arsenal", channelVerdict: 1) == 1)
        #expect(GFSportsLanguage.verdict(programme: nil, channelVerdict: -1) == -1)
    }

    // MARK: - Broadcasters

    @Test func `a broadcaster ESPN lists counts as whole words in the channel's name`() {
        #expect(GFSportsBroadcast.named(["NBC", "Tele"], in: "US: NBC HD"))
        #expect(GFSportsBroadcast.named(["NBA TV"], in: "NBA TV Canada"))
        #expect(!GFSportsBroadcast.named(["NBC"], in: "US: NBCSN"))
        #expect(!GFSportsBroadcast.named(["NBA TV"], in: "TV NBA"))
        #expect(!GFSportsBroadcast.named([], in: "US: NBC"))
    }
}
