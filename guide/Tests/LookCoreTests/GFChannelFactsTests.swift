import Foundation
@testable import LookCore
import Testing

/// The server's per-channel facts (Georgs, 6 Dec 2026: "sync this order with Oracle ... highest quality, English
/// commentary"): reading its file, and putting what it measured ahead of what names and guide lines claim.
struct GFChannelFactsTests {
    private func facts(_ json: String) -> [Int: GFServerChannelFacts]? {
        GFChannelFactsFile.decode(Data(json.utf8))
    }

    // MARK: - The file

    @Test func `a version 1 file reads every channel by its stream id`() throws {
        let read = try #require(facts("""
        {"version":1,"generated":"2026-12-06T17:10:00Z","channels":{
          "17":{"lang":"en","height":2160,"fps":50,"interlaced":false,"mbps":21.5,"ok":true,"rank":2,
                "country":"GB","num":101,"event":false},
          "18":{"lang":null,"height":null,"fps":null,"interlaced":null,"ok":null,"rank":null,"country":null,
                "num":102,"event":true}
        }}
        """))
        #expect(read.count == 2)
        #expect(read[17] == GFServerChannelFacts(
            lang: "en", height: 2160, fps: 50, interlaced: false, ok: true, rank: 2, country: "GB", num: 101,
            event: false
        ))
        #expect(read[18] == GFServerChannelFacts(num: 102, event: true))
    }

    @Test func `a field of an unexpected type is dropped alone, a broken channel alone`() throws {
        let read = try #require(facts("""
        {"version":1,"channels":{
          "1":{"lang":"en","height":"1080","fps":"fast","ok":true,"rank":3.0,"num":7.0},
          "2":"not a channel",
          "x":{"lang":"en"},
          "3":{"height":1079.6,"extra":{"nested":[1,2]}}
        }}
        """))
        #expect(read[1] == GFServerChannelFacts(lang: "en", ok: true, rank: 3, num: 7))
        #expect(read[2] == nil)
        #expect(read[3]?.height == 1080)
        #expect(read.count == 2)
    }

    @Test func `anything else is no file`() {
        #expect(facts(#"{"user_info":{"auth":1},"server_info":{}}"#) == nil)
        #expect(facts(#"{"version":2,"channels":{}}"#) == nil)
        #expect(facts("<html><body>Not found</body></html>") == nil)
        #expect(facts("[]") == nil)
        #expect(facts(#"{"version":1,"channels":{}}"#)?.isEmpty == true)
    }

    // MARK: - What the measurements mean

    @Test func `heights, frame rates and dead streams`() {
        #expect(GFServerChannelFacts(height: 2160).pictureRank == 4)
        #expect(GFServerChannelFacts(height: 1088).pictureRank == 3)
        #expect(GFServerChannelFacts(height: 720).pictureRank == 2)
        #expect(GFServerChannelFacts(height: 576).pictureRank == 0)
        #expect(GFServerChannelFacts(height: 0).pictureRank == nil)
        #expect(GFServerChannelFacts().pictureRank == nil)

        #expect(GFServerChannelFacts(fps: 50).motion == 2)
        #expect(GFServerChannelFacts(fps: 59.94).motion == 2)
        #expect(GFServerChannelFacts(fps: 25).motion == 1)
        #expect(GFServerChannelFacts().motion == 1)
        #expect(GFServerChannelFacts(fps: 12.5).motion == 0)

        #expect(GFServerChannelFacts(ok: false).isDead)
        #expect(!GFServerChannelFacts(ok: false, event: true).isDead, "a game's channel shows a holding screen first")
        #expect(!GFServerChannelFacts(ok: nil).isDead)
        #expect(!GFServerChannelFacts(ok: true).isDead)
    }

    @Test func `the server's language codes`() {
        #expect(GFSportsLanguage.ofServerCode("en") == 1)
        #expect(GFSportsLanguage.ofServerCode("EN") == 1)
        #expect(GFSportsLanguage.ofServerCode("en-GB") == 1)
        #expect(GFSportsLanguage.ofServerCode("eng") == 1)
        #expect(GFSportsLanguage.ofServerCode("ar") == -1)
        #expect(GFSportsLanguage.ofServerCode("de") == -1)
        #expect(GFSportsLanguage.ofServerCode("und") == nil)
        #expect(GFSportsLanguage.ofServerCode("mul") == nil)
        #expect(GFSportsLanguage.ofServerCode("") == nil)
        #expect(GFSportsLanguage.ofServerCode(nil) == nil)
    }

    @Test func `the guide line's language, then the server's, then the name's`() {
        #expect(GFSportsLanguage.verdict(programme: "Arabic commentary", server: 1, channelVerdict: 1) == -1)
        #expect(GFSportsLanguage.verdict(programme: "Live: Spurs v Arsenal", server: -1, channelVerdict: 1) == -1)
        #expect(GFSportsLanguage.verdict(programme: "Live: Spurs v Arsenal", server: nil, channelVerdict: 1) == 1)
        #expect(GFSportsLanguage.verdict(programme: nil, server: 1, channelVerdict: 0) == 1)
    }

    @Test func `measurements replace what the name claims`() {
        let claimed = GFSportsChannelFacts(onAirAtStart: true, language: 1, picture: 4, namedBroadcaster: true)
        #expect(claimed.measured(by: nil, region: "GB") == claimed)

        let upscaled = claimed.measured(by: GFServerChannelFacts(
            height: 1080, fps: 25, interlaced: true, ok: false, rank: 0, country: "gb"
        ), region: "GB")
        #expect(upscaled.picture == 3, "a \"4K\" name measured at 1080 lines")
        #expect(upscaled.motion == 1)
        #expect(!upscaled.progressive)
        #expect(upscaled.dead)
        #expect(upscaled.rank == nil, "no place 0")
        #expect(upscaled.local)
        #expect(upscaled.language == 1 && upscaled.onAirAtStart && upscaled.namedBroadcaster, "kept")

        let unmeasured = claimed.measured(by: GFServerChannelFacts(rank: 4, country: "US"), region: "GB")
        #expect(unmeasured.picture == 4, "the name's claim stays when nothing was measured")
        #expect(unmeasured.rank == 4)
        #expect(!unmeasured.local)
        #expect(!claimed.measured(by: GFServerChannelFacts(country: "GB"), region: nil).local)
    }

    // MARK: - The order with measurements

    private func channel(
        onAir: Bool = true, language: Int = 1, picture: Int = 3, server: GFServerChannelFacts,
        broadcaster: Bool = false
    ) -> GFSportsChannelFacts {
        GFSportsChannelFacts(onAirAtStart: onAir, language: language, picture: picture, namedBroadcaster: broadcaster)
            .measured(by: server, region: "GB")
    }

    @Test func `a dead stream goes last, then the order runs through every measurement`() {
        let dead = channel(picture: 4, server: GFServerChannelFacts(height: 2160, ok: false))
        let endedBuildUp = channel(onAir: false, server: GFServerChannelFacts(height: 720, ok: true))
        #expect(GFSportsChannelOrder.precedes(endedBuildUp, dead) == true)

        let smooth = channel(server: GFServerChannelFacts(height: 1080, fps: 50))
        let jerky = channel(server: GFServerChannelFacts(height: 1080, fps: 25))
        #expect(GFSportsChannelOrder.precedes(smooth, jerky) == true)

        let progressive = channel(server: GFServerChannelFacts(height: 1080, fps: 50, interlaced: false))
        let interlaced = channel(server: GFServerChannelFacts(height: 1080, fps: 50, interlaced: true))
        #expect(GFSportsChannelOrder.precedes(progressive, interlaced) == true)

        let home = channel(server: GFServerChannelFacts(height: 1080, fps: 50, rank: 9, country: "GB"))
        let abroad = channel(server: GFServerChannelFacts(height: 1080, fps: 50, rank: 1, country: "US"),
                             broadcaster: true)
        #expect(GFSportsChannelOrder.precedes(home, abroad) == true)

        let known = channel(server: GFServerChannelFacts(rank: 3))
        let lesser = channel(server: GFServerChannelFacts(rank: 40))
        let unranked = channel(server: GFServerChannelFacts())
        #expect(GFSportsChannelOrder.precedes(known, lesser) == true)
        #expect(GFSportsChannelOrder.precedes(lesser, unranked) == true)
        #expect(GFSportsChannelOrder.precedes(unranked, unranked) == nil)
    }

    @Test func `Spurs v Arsenal with the server's measurements`() {
        let channels: [(String, GFSportsChannelFacts)] = [
            ("Sky Sports Premier League (dead)", channel(picture: 3, server: GFServerChannelFacts(
                lang: "en", height: 1080, fps: 50, ok: false, rank: 2, country: "GB"
            ))),
            ("NBC (US)", channel(server: GFServerChannelFacts(
                lang: "en", height: 1080, fps: 59.94, ok: true, rank: 1, country: "US"
            ), broadcaster: true)),
            ("beIN Sports 1", channel(language: -1, server: GFServerChannelFacts(
                lang: "ar", height: 2160, fps: 50, ok: true, rank: 1, country: "QA"
            ))),
            ("Sky Sports Main Event HD", channel(server: GFServerChannelFacts(
                lang: "en", height: 1080, fps: 50, ok: true, rank: 1, country: "GB"
            ))),
            ("Sky Sports Main Event 4K", channel(picture: 4, server: GFServerChannelFacts(
                lang: "en", height: 2160, fps: 50, ok: true, rank: 3, country: "GB"
            ))),
            ("EV| Tottenham Hotspur v Arsenal", channel(server: GFServerChannelFacts(
                lang: "en", height: 1080, fps: 25, interlaced: true, ok: false, event: true
            )))
        ]
        let sorted = channels.sorted { GFSportsChannelOrder.precedes($0.1, $1.1) ?? false }.map(\.0)
        #expect(sorted == [
            "Sky Sports Main Event 4K", "Sky Sports Main Event HD", "NBC (US)", "EV| Tottenham Hotspur v Arsenal",
            "beIN Sports 1", "Sky Sports Premier League (dead)"
        ])
    }
}
