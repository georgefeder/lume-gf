import CoreGraphics
import Foundation

/// The iPhone Duo stood up half folded like a small laptop (Georgs, 23 Oct 2026: "like Netflix"): the picture goes above
/// the fold and the player's controls below it. iOS 27.1 reports the fold as a reserved region of kind `.division`
/// while the phone is partly open; this works out the two areas from it.
nonisolated enum GFTabletopLayout {
    struct Split: Equatable {
        /// Above the fold: the picture.
        var video: CGRect
        /// Below the fold: the controls.
        var panel: CGRect
        /// The line the screen bends along: the middle of the strip iOS keeps clear between the two.
        var hinge: CGFloat { (video.maxY + panel.minY) / 2 }
    }

    /// The least height either side of the fold needs before the player splits: the controls' bars and buttons need
    /// about this much below it.
    static let minimumSide: CGFloat = 320

    /// The split for a view of `size` with the fold areas iOS reports for it (same coordinates), or nil: no fold
    /// across the view (flat open, closed, or folded like a book, where the fold runs top to bottom), or one too near
    /// an edge to leave room on both sides.
    static func split(size: CGSize, folds: [CGRect]) -> Split? {
        guard let fold = folds.first(where: { $0.width > $0.height }),
              fold.minY >= minimumSide, size.height - fold.maxY >= minimumSide
        else { return nil }
        return Split(video: CGRect(x: 0, y: 0, width: size.width, height: fold.minY),
                     panel: CGRect(x: 0, y: fold.maxY, width: size.width, height: size.height - fold.maxY))
    }

    /// Which way each fold in a view of `size` runs, coarsely, so it changes when the phone is turned or folded and not
    /// with every degree of the hinge: "across 669x951" or "down 951x669"; nil without a fold.
    static func foldWays(folds: [CGRect], size: CGSize) -> String? {
        guard !folds.isEmpty else { return nil }
        let ways = folds.map { $0.width > $0.height ? "across" : "down" }.joined(separator: ", ")
        return "\(ways) \(Int(size.width))x\(Int(size.height))"
    }

    /// How far, in points, the fold's edges may move on the same screen before the player is laid out around them
    /// again. Apple: "As someone folds and unfolds the device, your layout changes with the division", its updates
    /// arriving in layout passes. Laying the whole player out at each one can keep the main thread busy, where KSPlayer
    /// draws the video, and once the video is a second behind the sound KSPlayer drops it to the next keyframe: the
    /// likely cause of build 150's freeze (Georgs, 4 Dec: moving the hinge past about 100° and back, "the video just
    /// freezes", and goes on a few seconds after the hinge stops; the live log's "Duo fold:" lines tell).
    static let foldSlack: CGFloat = 32

    /// How far the fold moved from the split shown to one read now, in points (the edge that moved more), or nil when
    /// they split different screens (a turn, a new window), which always lays the player out again.
    static func foldMove(from shown: Split, to read: Split) -> CGFloat? {
        guard shown.video.origin == read.video.origin, shown.video.width == read.video.width,
              shown.panel.width == read.panel.width, shown.panel.maxY == read.panel.maxY
        else { return nil }
        return max(abs(shown.video.maxY - read.video.maxY), abs(shown.panel.minY - read.panel.minY))
    }

    /// Whether the fold read now waits until the hinge has stood still before the player is laid out to it: the fold
    /// moved less than `foldSlack` on the same screen, or its region went (nil) while the screen kept its size, as it
    /// may for a moment while the hinge moves. Anything else, a turn above all, is laid out at once.
    static func waitsForStillHinge(shown: Split, read: Split?, size: CGSize) -> Bool {
        guard let read else { return shown.video.width == size.width && shown.panel.maxY == size.height }
        return (foldMove(from: shown, to: read) ?? foldSlack) < foldSlack
    }

    /// The picture, as big as its shape fits above the fold, in the middle of the upper half: as much black above it as
    /// between it and the hinge (Georgs, 26 Dec, on build 166, where it stood on the fold: "towards the bottom, like more
    /// towards the hinge ... it should be like more centered"). The half ends at the hinge, not at iOS's strip round it:
    /// seen from the front, a strip bent evenly turns the corner 1 to 6 points below its middle (130° to 90° open), so
    /// the middle is within 3 points of the seen one. A picture too tall for that (4:3) keeps off the strip, which
    /// bends. All of the room above the strip while the shape is unknown.
    /// The glow stays as it was: light from a picture this far up is brightest about 80 to 90 points from the hinge
    /// (45 to 50 from one on the fold), nearer to where the glow is full (`glowEaseIn`).
    static func picture(in split: Split, aspect: CGFloat?) -> CGRect {
        let video = split.video
        guard let aspect, aspect > 0 else { return video }
        let height = min(video.height, video.width / aspect)
        let width = min(video.width, height * aspect)
        let centred = video.minY + (split.hinge - video.minY - height) / 2
        return CGRect(x: video.midX - width / 2, y: min(centred, video.maxY - height), width: width, height: height)
    }

    /// The longest the reflection gets, leaning far forward: the glow is drawn this long and stretched to the hinge's.
    static let longestStretch: CGFloat = 1.6

    /// How long the reflection below the fold is, as a share of the picture's height, at a hinge angle in degrees (0
    /// closed, 180 flat; nil unknown: 1). What a mirror lying where the lower half lies would show of the upper half to
    /// someone in front of the phone (eye 5 heights of the upper half in front of the fold and 3.75 above the table,
    /// about 37° up as seen from the fold): about as long as the picture when it stands upright, longer as it leans
    /// forward, shorter as it opens, and nothing once the upper half leans back past the eye's line, about 143° open:
    /// its mirror image is then behind the fold (Georgs, 24 Oct: Netflix's "stretches depending on the hinge,
    /// constantly reacts"; 4 Dec, on build 149: unfolding "basically fully, it's still there, which doesn't make
    /// sense", builds 145 to 149 kept 15% of it to the end).
    static func reflectionStretch(hingeDegrees: Double?) -> CGFloat {
        guard let hingeDegrees else { return 1 }
        let angle = hingeDegrees * .pi / 180
        let eyeOut = 5.0, eyeUp = 3.75
        let reach = eyeOut + eyeUp * (cos(angle) - eyeOut) / (eyeUp + sin(angle))
        return min(longestStretch, max(0, CGFloat(reach)))
    }

    /// How strong the glow below the fold is along its length (0 at the fold, 1 at its foot), as a share of its full
    /// strength: nothing at the fold, rising smoothly to full `glowEaseIn` of the way down, then falling smoothly to
    /// nothing at `glowFadeEnd` (Video.js: "transparent 80%"). Both curves level off where they meet, so no row stands
    /// out as a line. Georgs, 3 Dec, on build 145's Apple mirror and the glow before it: no "really hard line of where
    /// the reflection starts towards the hinge", it "should gradually ease into the reflection".
    static func glowStrength(along: Double) -> Double {
        if along <= 0 || along >= glowFadeEnd { return 0 }
        if along < glowEaseIn { return smoothStep(along / glowEaseIn) }
        return 1 - smoothStep((along - glowEaseIn) / (glowFadeEnd - glowEaseIn))
    }

    /// Where the glow reaches full strength, as a share of its length.
    static let glowEaseIn = 0.25
    /// Where the glow has faded out, as a share of its length.
    static let glowFadeEnd = 0.8

    /// How strong the whole glow is at a hinge angle in degrees, as a share of its strength standing upright (nil
    /// unknown: as upright, like the stretch): how much of the upper screen's light falls on the lower half, which is
    /// what lights the glow. For two halves hinged at an angle that share is 1 - sin(angle / 2) (the view factor of two
    /// long plates sharing an edge; for the Duo's halves, 1.42 times as wide as deep, a simulation gives the same
    /// within 3%): full upright, about half by 120°, a fifth by 140°, nothing flat. Never stronger than upright, so
    /// leaning forward keeps Video.js's strength. Georgs, 4 Dec, on build 149 (which did the opposite, softer upright):
    /// "it should be more precise and like mathematically accurate".
    static func glowOpacity(hingeDegrees: Double?) -> Double {
        guard let hingeDegrees else { return 1 }
        let lit = { (degrees: Double) in 1 - sin(min(degrees, 180) * .pi / 360) }
        return min(1, max(0, lit(hingeDegrees) / lit(90)))
    }

    /// 0 to 1 with no jump in pace at either end.
    private static func smoothStep(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// A pretend fold across the middle, for test builds' screenshots (no simulator command folds an iPhone Duo).
    static func demoFold(size: CGSize) -> CGRect {
        CGRect(x: 0, y: size.height / 2 - 12, width: size.width, height: 24)
    }

    /// Whether the player's controls take the whole width of a screen this `size`, with these safe-area insets at its
    /// sides. The iPhone Duo's front screen keeps a column down one side for the clock, the signal and the camera
    /// (Georgs, 31 Oct: the controls stopped about 84 points short of the picture, which runs under the column). Only
    /// on an upright screen: an iPhone on its side has the Dynamic Island in its side inset, which the controls keep
    /// clear of.
    static func controlsUseWholeWidth(size: CGSize, leading: CGFloat, trailing: CGFloat) -> Bool {
        size.height > size.width && max(leading, trailing) > 0
    }

    /// An iPhone screen at least this wide, held upright, is an iPhone Duo's: its outer one is 466 points wide, its
    /// inner one 669, every other iPhone's 440 at most.
    static let duoWidth: CGFloat = 450

    /// Whether the player stands alone on a screen this `size` (the whole screen, its side insets included), with no
    /// guide, episodes or details below it: both of the iPhone Duo's screens, held upright. Georgs on the outer one (29
    /// Dec, on build 170, the picture small and its buttons over the clock): "just make it how it was before, that it
    /// just enters the player and that's it"; on the inner one (2 Jan, on build 171): "the video is just centered on the
    /// screen and there's no EPG at the bottom". The outer screen also tells by its side column, should a larger display
    /// zoom make it narrower. Other iPhones and the iPad keep Lume's pane.
    static func playerStandsAlone(size: CGSize, leading: CGFloat, trailing: CGFloat, isPad: Bool) -> Bool {
        guard !isPad, size.height > size.width else { return false }
        return size.width >= duoWidth || max(leading, trailing) > 0
    }
}
