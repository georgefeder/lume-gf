import CoreGraphics
@testable import LookCore
import Testing

struct GFTabletopLayoutTests {
    // the iPhone Duo's inner display in portrait, in points at 3x (2007 x 2853 px)
    let duo = CGSize(width: 669, height: 951)
    // Apple's 40 pt strip across its middle, which bends along 475.5
    let strip = CGRect(x: 0, y: 455.5, width: 669, height: 40)

    @Test func `a fold across the screen puts the picture above it and the controls below`() {
        let fold = CGRect(x: 0, y: 470, width: 669, height: 11)
        let split = GFTabletopLayout.split(size: duo, folds: [fold])
        #expect(split?.video == CGRect(x: 0, y: 0, width: 669, height: 470))
        #expect(split?.panel == CGRect(x: 0, y: 481, width: 669, height: 470))
    }

    @Test func `no fold, or one folded like a book, keeps the player whole`() {
        #expect(GFTabletopLayout.split(size: duo, folds: []) == nil)
        let book = CGRect(x: 330, y: 0, width: 11, height: 669)
        #expect(GFTabletopLayout.split(size: CGSize(width: 951, height: 669), folds: [book]) == nil)
    }

    @Test func `which way a fold runs is told apart, not where the hinge moves it`() {
        let across = { (y: CGFloat, height: CGFloat) in
            GFTabletopLayout.foldWays(folds: [CGRect(x: 0, y: y, width: 669, height: height)], size: duo)
        }
        #expect(across(455.5, 40) == "across 669x951")
        #expect(across(455.5, 40) == across(450, 51))
        let book = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        #expect(GFTabletopLayout.foldWays(folds: [book], size: CGSize(width: 951, height: 669)) == "down 951x669")
        #expect(GFTabletopLayout.foldWays(folds: [], size: duo) == nil)
    }

    @Test func `the fold iOS reports on a standing Duo splits the player, with and without the bars' room`() {
        // Apple's 40 pt strip centred on the 951 pt screen; Lume's layout measures it without the safe area
        #expect(GFTabletopLayout.split(size: duo, folds: [CGRect(x: 0, y: 455.5, width: 669, height: 40)]) != nil)
        let inside = CGSize(width: 669, height: 951 - 84 - 34)
        #expect(GFTabletopLayout.split(size: inside, folds: [CGRect(x: 0, y: 455.5 - 84, width: 669, height: 40)]) != nil)
    }

    @Test func `a fold too near an edge keeps the player whole`() {
        #expect(GFTabletopLayout.split(size: duo, folds: [CGRect(x: 0, y: 60, width: 669, height: 10)]) == nil)
        #expect(GFTabletopLayout.split(size: duo, folds: [CGRect(x: 0, y: 880, width: 669, height: 10)]) == nil)
        // the controls need about 320 pt below the fold
        #expect(GFTabletopLayout.split(size: duo, folds: [CGRect(x: 0, y: 640, width: 669, height: 11)]) == nil)
        #expect(GFTabletopLayout.split(size: duo, folds: [CGRect(x: 0, y: 600, width: 669, height: 11)]) != nil)
    }

    @Test func `the fold moving with the hinge is measured on the same screen only`() throws {
        let split = { (size: CGSize, fold: CGRect) in GFTabletopLayout.split(size: size, folds: [fold]) }
        let shown = try #require(split(duo, CGRect(x: 0, y: 470, width: 669, height: 11)))
        // the fold region a little wider as the phone opens: 6 pt up at its top, 9 down at its bottom
        let wider = try #require(split(duo, CGRect(x: 0, y: 464, width: 669, height: 26)))
        #expect(GFTabletopLayout.foldMove(from: shown, to: wider) == 9)
        #expect(GFTabletopLayout.foldMove(from: shown, to: shown) == 0)
        #expect(9 < GFTabletopLayout.foldSlack)
        // another screen (turned, or another window size) always counts as new
        let taller = try #require(split(CGSize(width: 669, height: 1000), CGRect(x: 0, y: 470, width: 669, height: 11)))
        #expect(GFTabletopLayout.foldMove(from: shown, to: taller) == nil)
        let thin = try #require(split(CGSize(width: 600, height: 951), CGRect(x: 0, y: 470, width: 600, height: 11)))
        #expect(GFTabletopLayout.foldMove(from: shown, to: thin) == nil)
    }

    @Test func `small fold moves and a fold gone for a moment wait for the hinge to stand still`() throws {
        let split = { (size: CGSize, fold: CGRect) in GFTabletopLayout.split(size: size, folds: [fold]) }
        let waits = GFTabletopLayout.waitsForStillHinge(shown:read:size:)
        let shown = try #require(split(duo, CGRect(x: 0, y: 470, width: 669, height: 11)))
        let near = try #require(split(duo, CGRect(x: 0, y: 464, width: 669, height: 26)))
        let far = try #require(split(duo, CGRect(x: 0, y: 420, width: 669, height: 11)))
        #expect(waits(shown, near, duo))
        #expect(!waits(shown, far, duo))
        #expect(waits(shown, nil, duo))
        // turned: the screen is another size, the player is laid out at once
        let turned = CGSize(width: 951, height: 669)
        #expect(!waits(shown, nil, turned))
        let tall = try #require(split(CGSize(width: 669, height: 1000), CGRect(x: 0, y: 470, width: 669, height: 11)))
        #expect(!waits(shown, tall, CGSize(width: 669, height: 1000)))
    }

    @Test func `the picture sits in the middle of the upper half`() throws {
        let split = try #require(GFTabletopLayout.split(size: duo, folds: [strip]))
        #expect(split.hinge == 475.5)
        let wide = GFTabletopLayout.picture(in: split, aspect: 16.0 / 9)
        #expect(wide.width == 669 && abs(wide.height - 376.3) < 0.1)
        #expect(abs(wide.minY - 49.6) < 0.1) // as much black above it ...
        #expect(abs((split.hinge - wide.maxY) - wide.minY) < 0.001) // ... as down to the hinge
        // a film's wider shape too
        let film = GFTabletopLayout.picture(in: split, aspect: 2.39)
        #expect(abs((split.hinge - film.maxY) - film.minY) < 0.001)
        // all the room above the strip while the shape is unknown
        #expect(GFTabletopLayout.picture(in: split, aspect: nil) == split.video)
    }

    @Test func `the picture never reaches into the strip that bends`() throws {
        let split = try #require(GFTabletopLayout.split(size: duo, folds: [strip]))
        // narrower than the room (a 4:3 channel): all of its height, centred across
        let old = GFTabletopLayout.picture(in: split, aspect: 1)
        #expect(old == CGRect(x: 106.75, y: 0, width: 455.5, height: 455.5))
        // nearly as tall as the room: stands on the strip rather than in it
        let tall = GFTabletopLayout.picture(in: split, aspect: 1.5)
        #expect(tall.height == 446 && tall.maxY == 455.5)
        for step in 0 ... 200 { // every shape from 1:1 to 3:1
            let picture = GFTabletopLayout.picture(in: split, aspect: 1 + CGFloat(step) / 100)
            #expect(picture.minY >= 0 && picture.maxY <= split.video.maxY)
        }
    }

    @Test func `the reflection follows the hinge`() {
        let upright = GFTabletopLayout.reflectionStretch(hingeDegrees: 90)
        #expect(abs(upright - 1.053) < 0.01)
        #expect(GFTabletopLayout.reflectionStretch(hingeDegrees: 75) > upright)
        #expect(GFTabletopLayout.reflectionStretch(hingeDegrees: 110) < upright)
        let opened = GFTabletopLayout.reflectionStretch(hingeDegrees: 110)
        #expect(GFTabletopLayout.reflectionStretch(hingeDegrees: 130) < opened)
        #expect(GFTabletopLayout.reflectionStretch(hingeDegrees: nil) == 1)
    }

    @Test func `the reflection is gone once the upper half leans back past the eye's line`() {
        let stretch = GFTabletopLayout.reflectionStretch(hingeDegrees:)
        #expect(stretch(140) > 0 && stretch(140) < 0.1)
        #expect(stretch(145) == 0)
        #expect(stretch(170) == 0)
        #expect(stretch(180) == 0)
        // shorter step by step as it opens, no jump between neighbouring degrees
        var previous = stretch(90)
        for degrees in 91 ... 180 {
            let now = stretch(Double(degrees))
            #expect(now <= previous)
            #expect(previous - now < 0.03)
            previous = now
        }
    }

    @Test func `the glow eases in from nothing at the fold and fades out by 80%`() {
        let strength = GFTabletopLayout.glowStrength(along:)
        #expect(strength(0) == 0)
        #expect(strength(-0.1) == 0)
        #expect(strength(0.02) < 0.03) // no line by the hinge: barely there just below it
        #expect(abs(strength(GFTabletopLayout.glowEaseIn) - 1) < 0.000_001)
        #expect(strength(0.8) == 0)
        #expect(strength(1) == 0)
        // up all the way in, down all the way out, no step between neighbouring rows anywhere
        var previous = 0.0
        for step in 1 ... 1000 {
            let along = Double(step) / 1000, now = strength(along)
            #expect(now >= 0 && now <= 1)
            #expect(abs(now - previous) < 0.01)
            if along <= GFTabletopLayout.glowEaseIn { #expect(now >= previous) } else { #expect(now <= previous) }
            previous = now
        }
    }

    @Test func `the glow dims with the light the upper screen casts on the lower half`() {
        let share = GFTabletopLayout.glowOpacity(hingeDegrees:)
        #expect(abs(share(90) - 1) < 0.000_001)
        #expect(share(70) == 1) // leaning forward: no stronger than upright
        #expect(share(nil) == 1) // unknown: as upright, like the stretch
        #expect(abs(share(120) - 0.457) < 0.01) // 1 - sin 60° over 1 - sin 45°
        #expect(share(140) < 0.25)
        #expect(share(180) == 0)
        #expect(share(190) == 0)
        // dimmer step by step as it opens, no jump between neighbouring degrees
        var previous = share(90)
        for degrees in 91 ... 180 {
            let now = share(Double(degrees))
            #expect(now <= previous)
            #expect(previous - now < 0.03)
            previous = now
        }
    }

    @Test func `the controls take the whole width beside the front screen's side column, and only there`() {
        let front = CGSize(width: 457, height: 678)
        #expect(GFTabletopLayout.controlsUseWholeWidth(size: front, leading: 0, trailing: 84))
        #expect(GFTabletopLayout.controlsUseWholeWidth(size: front, leading: 84, trailing: 0)) // turned round
        #expect(!GFTabletopLayout.controlsUseWholeWidth(size: CGSize(width: 402, height: 874), leading: 0, trailing: 0))
        // an iPhone on its side: the Dynamic Island's inset stays clear
        let sideways = CGSize(width: 874, height: 402)
        #expect(!GFTabletopLayout.controlsUseWholeWidth(size: sideways, leading: 62, trailing: 62))
    }

    /// Georgs, 29 Dec, on build 170: no guide below the player on the Duo's outer screen.
    @Test func thePlayerStandsAloneOnBothOfTheDuosScreens() {
        func alone(_ width: CGFloat, _ height: CGFloat, _ leading: CGFloat = 0, _ trailing: CGFloat = 0,
                   isPad: Bool = false) -> Bool {
            GFTabletopLayout.playerStandsAlone(size: CGSize(width: width, height: height), leading: leading,
                                               trailing: trailing, isPad: isPad)
        }
        #expect(alone(466, 678, 0, 84)) // the outer screen
        #expect(alone(466, 678, 84, 0)) // turned round
        #expect(alone(400, 582, 0, 72)) // at a larger display zoom
        #expect(alone(669, 951)) // the inner screen, with a column at its side or without
        #expect(alone(669, 951, 0, 84))
        // every other iPhone keeps the pane, the biggest too, and so does the iPad
        #expect(!alone(402, 874))
        #expect(!alone(440, 956))
        #expect(!alone(744, 1133, isPad: true))
        #expect(!alone(1032, 1376, isPad: true))
        // on its side there is no pane anyway
        #expect(!alone(678, 466, 0, 84))
        #expect(!alone(951, 669))
    }

    @Test func `the pretend fold splits the screen in the middle`() {
        let split = GFTabletopLayout.split(size: duo, folds: [GFTabletopLayout.demoFold(size: duo)])
        #expect(split?.video.height == 463.5 && split?.panel.height == 463.5)
    }
}
