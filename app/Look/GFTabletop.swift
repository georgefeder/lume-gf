import CoreGraphics
import CoreVideo
import Foundation
import KSPlayer
import OSLog
import QuartzCore
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Lume GF: the iPhone Duo stood up half folded like a small laptop (`GFTabletopLayout`; Georgs, 23 Oct 2026: "like
/// Netflix"): the player's picture above the fold, its controls below over a dim reflection of the picture. iOS 27.1
/// reports the fold as a reserved region of kind `.division`, active only while the phone is partly open; the player's
/// landscape lock lets go meanwhile (`PlayerOrientationLock`), so the phone can stand in portrait with the fold across.
@MainActor
@Observable
final class GFTabletop {
    static let shared = GFTabletop()
    /// iOS reports an active fold: the phone is partly open (or the demo pretends it is).
    private(set) var isPartlyOpen = false
    /// A pending "no fold any more", confirmed after `settle` (a turn can hide the fold for a moment).
    @ObservationIgnored private var closing: Task<Void, Never>?
    private static let settle: Duration = .milliseconds(600)
    /// How far the phone is open, in degrees (assumed 0 closed, 180 flat; Apple does not say), nil until iOS tells:
    /// the reflection's fade follows it (`GFTabletopLayout.reflectionFadeEnd`). Read by the fade each frame.
    @ObservationIgnored private(set) var hingeDegrees: Double?
    /// The last ten degrees logged, so the report shows the angles the phone stood at without a line per degree.
    @ObservationIgnored private var loggedTens: Int?
    /// The side of the player's screen iOS keeps a column on, upright (the iPhone Duo's outer screen: clock, signal
    /// and camera down the right; `GFTabletopLayout.controlsUseWholeWidth`), nil without one. Told by the player's own
    /// window (`GFWindowProbe`): the Duo can have a window on each screen, and the first one found was not always the
    /// player's (Georgs, 1 Nov, on build 86: the buttons narrow again).
    private(set) var sideColumn: HorizontalEdge?

    /// The player's window, as its probe saw it.
    func windowMeasured(size: CGSize, leading: CGFloat, trailing: CGFloat) {
        let column: HorizontalEdge? = GFTabletopLayout.controlsUseWholeWidth(size: size, leading: leading,
                                                                             trailing: trailing)
            ? (trailing >= leading ? .trailing : .leading) : nil
        guard column != sideColumn else { return }
        sideColumn = column
        let side = column.map { $0 == .trailing ? "right" : "left" } ?? "none"
        Self.log("side column: \(side) (\(Int(size.width))x\(Int(size.height)), insets \(Int(leading)) and "
            + "\(Int(trailing)))")
    }

    private init() {
        #if GF_DEMO
            hingeDegrees = GFDemo.hinge
        #endif
    }

    /// The hinge moved: its angle counts while the phone is partly open (closed, the simulator says 0°). Test builds
    /// keep their `-GFDemoHinge`.
    private func forgetHinge() {
        #if GF_DEMO
            if GFDemo.hinge != nil { return }
        #endif
        hingeDegrees = nil
        loggedTens = nil
        NotificationCenter.default.post(name: Self.hingeChanged, object: nil)
    }

    /// Posted when `hingeDegrees` changes: the reflection's fade, paused while it has nothing to follow, follows again.
    static let hingeChanged = Notification.Name("GFTabletopHingeChanged")

    func hingeMoved(degrees: Double?, partlyOpen: Bool) {
        #if GF_DEMO
            if GFDemo.hinge != nil { return }
        #endif
        guard partlyOpen else { return }
        if degrees != hingeDegrees {
            hingeDegrees = degrees
            NotificationCenter.default.post(name: Self.hingeChanged, object: nil)
        }
        let tens = degrees.map { Int(($0 / 10).rounded()) }
        guard tens != loggedTens else { return }
        loggedTens = tens
        Self.log("hinge at " + (degrees.map { "\(Int($0.rounded()))°" } ?? "no angle"))
    }

    /// What the player's fold reader sees now. A fold counts at once; its end only once it has stayed gone, so a
    /// moment without one while the phone turns cannot lock landscape again and turn it back.
    func foldChanged(partlyOpen: Bool) {
        closing?.cancel()
        closing = nil
        if partlyOpen {
            set(true)
        } else if isPartlyOpen {
            closing = Task { [weak self] in
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled else { return }
                self?.forgetHinge() // opened flat or closed: the angle it stood at is gone
                self?.set(false)
            }
        }
    }

    /// The player that read the fold is gone: nothing is split any more (another engine may open next).
    func readerGone() {
        closing?.cancel()
        closing = nil
        set(false)
    }

    private func set(_ open: Bool) {
        guard open != isPartlyOpen else { return }
        isPartlyOpen = open
        Self.log(open ? "partly open" : "open flat, closed or player gone")
        #if os(iOS)
            PlayerOrientationLock.gfFoldChanged()
        #endif
    }

    /// A line in Lume's diagnostic report ("Duo fold: ..."): what iOS reported and what the player did with it.
    static func log(_ text: String) {
        Logger.player.info("\("Duo fold: " + text, privacy: .public)")
        #if GF_DEMO
            GFDemo.logTabletop(text)
        #endif
    }

    static func text(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
    }

    /// What the reader saw, for the diagnostic report.
    static func describe(folds: [CGRect], size: CGSize, split: GFTabletopFrames?) -> String {
        let regions = folds.map { "\(Int($0.width))x\(Int($0.height)) at \(Int($0.minX)),\(Int($0.minY))" }
        let shape = split.map { "split \(Int($0.video.height)) above, \(Int($0.panel.height)) below" } ?? "whole"
        let screen = "\(Int(size.width))x\(Int(size.height))"
        return "\(folds.count) fold region(s) [\(regions.joined(separator: "; "))] on \(screen): \(shape)"
    }

    /// The player's top row keeps all its buttons on the left: the screen's side column is on the right, with the
    /// camera at its top (the iPhone Duo's outer screen; Georgs, 31 Oct: "there's a camera in the top right"). The
    /// row's other buttons cross the whole width (`gfControlsBesideSideColumn`), the top right stays clear.
    static var topButtonsOnTheLeft: Bool {
        shared.sideColumn == .trailing
    }

    /// Test builds' `-GFDemoFold 1`: a pretend fold across the middle (no simulator command folds an iPhone Duo).
    static var demoFold: Bool {
        #if GF_DEMO
            GFDemo.fold
        #else
            false
        #endif
    }

    /// The fold areas iOS reports for the view `proxy` measures (iOS 27.1 on), or the demo's pretend one.
    /// `GF_FOLD_API`: set by our builds made with Xcode 27.1 (the TestFlight archive, the screenshots); the simulator
    /// tests' older Xcode has no `reservedRegions`.
    static func folds(_ proxy: GeometryProxy) -> [CGRect] {
        if demoFold { return [GFTabletopLayout.demoFold(size: proxy.size)] }
        #if os(iOS) && GF_FOLD_API
            if #available(iOS 27.1, *) {
                return proxy.reservedRegions(kind: .division).map(\.frame)
            }
        #endif
        return []
    }
}

/// Where the split player's parts go, in the whole screen's coordinates.
nonisolated struct GFTabletopFrames: Equatable {
    var video: CGRect
    var panel: CGRect
    /// The home indicator's room at the bottom of the panel.
    var bottomInset: CGFloat

    /// The reflection: the panel, below the crease, which stays black (Georgs, 24 Oct, on build 74 drawn across the
    /// crease: on Netflix it "faintly starts only at the top of the bottom screen, already kind of after the crease").
    var reflection: CGRect {
        panel
    }
}

/// The picture's shape while the player is split, kept out of the player's own state: the picture stands on the fold
/// (`GFTabletopLayout.picture`) with Apple's mirror of it below (`gfTabletopPicture`).
@MainActor
@Observable
final class GFReflection {
    /// The picture's shape (width over height as shown), nil until a frame tells.
    private(set) var videoAspect: CGFloat?

    func setAspect(_ aspect: CGFloat?) {
        guard let aspect, aspect.isFinite, aspect > 0, abs(aspect - (videoAspect ?? 0)) > 0.005 else { return }
        videoAspect = aspect
    }

    /// The shape a frame shows at: its size with the stream's pixel shape (non-square pixels, as some SD channels).
    nonisolated static func aspect(of frame: PixelBufferProtocol) -> CGFloat? {
        let pixel = frame.aspectRatio
        guard frame.width > 0, frame.height > 0, pixel.width > 0, pixel.height > 0 else { return nil }
        return CGFloat(frame.width) * pixel.width / (CGFloat(frame.height) * pixel.height)
    }
}

extension View {
    /// Reads the fold across the player into `frames` (nil when there is none) and tells `GFTabletop` whether the
    /// phone is partly open.
    func gfReadsFold(into frames: Binding<GFTabletopFrames?>) -> some View {
        modifier(GFFoldReader(frames: frames))
    }

    /// Pins a layer of the player to one band of the split screen, across its whole width: the rows of `rect`
    /// (whole-screen coordinates), in the half by the screen's `edge`, with `bottomInset` kept clear for the home
    /// indicator. Unchanged when the player is not split.
    /// Nothing here may be as wide or as tall as the screen: the layers then grew the player, the fold was read on the
    /// bigger player, and round it went until the controls hung 84 points off the left (CI runs 40080430709 to
    /// 40085607543). So a band above the fold hangs from the top by its bottom row, one below stands on the bottom.
    func gfTabletopArea(_ rect: CGRect?, from edge: VerticalEdge, bottomInset: CGFloat = 0) -> some View {
        padding(.bottom, rect == nil ? 0 : bottomInset)
            .frame(height: rect?.height)
            #if GF_DEMO
                .background { GFDemoLanding(rect: rect) }
            #endif
            .frame(height: edge == .top ? rect?.maxY : nil, alignment: .bottom)
            .frame(maxWidth: rect == nil ? nil : .infinity, maxHeight: rect == nil ? nil : .infinity,
                   alignment: edge == .top ? .top : .bottom)
            .ignoresSafeArea(edges: rect == nil ? [] : .all)
    }
}

extension View {
    /// The video above the fold, as `gfTabletopArea` places it, after `ignoresSafeArea()`; from iOS 26, down through
    /// the crease and most of the panel below the fold, that part kept as safe area, so SwiftUI's background extension
    /// effect mirrors and blurs the playing video into it, every frame (Georgs, 1 Dec: in place of our own glow, which
    /// copied and blurred frames itself, about once a second for 10-bit software decoding; simulator runs 46553590491
    /// and 46613833538). `GFVideoReflection` over it tones it down.
    /// The view keeps one shape whether or not the player is split: a new shape when the fold is read made a new video
    /// view, which KSPlayer never drew into (run 46546973765: the picture black, sound playing).
    @ViewBuilder
    func gfTabletopPicture(_ picture: CGRect?, frames: GFTabletopFrames?) -> some View {
        #if os(iOS)
            if #available(iOS 26.0, *) {
                let below = picture.flatMap { picture in
                    frames.map { GFTabletopLayout.mirrorDepth(pictureFoot: picture.maxY, panel: $0.panel) }
                } ?? 0
                modifier(GFVideoMirror(below: below))
                    .gfTabletopArea(picture.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width,
                                                         height: $0.height + below) }, from: .top)
            } else {
                ignoresSafeArea().gfTabletopArea(picture, from: .top)
            }
        #else
            ignoresSafeArea().gfTabletopArea(picture, from: .top)
        #endif
    }

    /// The player's controls across the whole width, as the picture is, on an upright screen with a column at its side
    /// (the iPhone Duo's outer screen: `GFTabletopLayout.controlsUseWholeWidth`). Their own margins keep them off the
    /// edge; the top row leaves the column's top, where the camera is, clear (`GFTabletop.topButtonsOnTheLeft`).
    func gfControlsBesideSideColumn() -> some View {
        modifier(GFSideColumnWidth())
    }
}

#if os(iOS)
    /// The video with Apple's mirror of it in the band `below` it (`gfTabletopPicture`), kept as safe area; above and
    /// at the sides the video ignores the screen's safe area as the player's always has. Unsplit (nothing below), the
    /// video as before: the whole screen, no effect.
    @available(iOS 26.0, *)
    private struct GFVideoMirror: ViewModifier {
        let below: CGFloat

        func body(content: Content) -> some View {
            content
                .ignoresSafeArea(edges: below > 0 ? [.top, .horizontal] : .all)
                .backgroundExtensionEffect(isEnabled: below > 0)
                .safeAreaPadding(.bottom, below)
        }
    }
#endif

private struct GFSideColumnWidth: ViewModifier {
    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(edges: GFTabletop.shared.sideColumn == nil ? [] : .horizontal)
            // each player engine's controls tell their own window (KSPlayer's also from its fold reader)
            #if os(iOS)
            .background { GFWindowProbe().allowsHitTesting(false) }
            #endif
    }
}

#if os(iOS)
    /// Tells `GFTabletop` the size and side insets of the window the player is in, whenever they change (a fold, an
    /// unfold, a turn). A plain view in the player's own window: it cannot pick another screen's.
    private struct GFWindowProbe: UIViewRepresentable {
        func makeUIView(context _: Context) -> Probe {
            Probe()
        }

        func updateUIView(_: Probe, context _: Context) {}

        final class Probe: UIView {
            override init(frame: CGRect) {
                super.init(frame: frame)
                isUserInteractionEnabled = false
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("not from a storyboard")
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                report()
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                report()
            }

            override func safeAreaInsetsDidChange() {
                super.safeAreaInsetsDidChange()
                report()
            }

            /// After this layout pass: SwiftUI's state may not change while it lays the player out.
            private func report() {
                guard let window else { return }
                let (size, insets) = (window.bounds.size, window.safeAreaInsets)
                Task { @MainActor in
                    GFTabletop.shared.windowMeasured(size: size, leading: insets.left, trailing: insets.right)
                }
            }
        }
    }
#endif

/// The player's close button while a channel has not started: the controls wait for the picture, and a channel stuck
/// loading left nothing to tap (Georgs, 1 Nov: "while its loading the screen is inactive"). Where the controls' own
/// close button is, so it stays put when they come.
struct GFLoadingCloseButton: View {
    let onClose: () -> Void

    var body: some View {
        VStack {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .glassEffectCompat(.regularInteractive, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }
}

#if GF_DEMO
    /// Screenshot builds: where a layer meant for `rect` really landed on screen.
    private struct GFDemoLanding: View {
        let rect: CGRect?

        var body: some View {
            GeometryReader { proxy in
                let landed = proxy.frame(in: .global)
                Color.clear.onChange(of: landed, initial: true) { _, landed in
                    guard let rect else { return }
                    GFTabletop.log("layer for \(GFTabletop.text(rect)) landed at \(GFTabletop.text(landed))")
                }
            }
        }
    }
#endif

private struct GFFoldReader: ViewModifier {
    @Binding var frames: GFTabletopFrames?
    /// Bumped when the hinge's status changes (closed, partly open, flat), so the fold is read again even when the
    /// screen's size stays the same. Not by its angle: that reread the player's layout on every degree and the picture
    /// stuttered while the hinge moved (Georgs, 28 Oct, on build 81).
    @State private var hingeMoves = 0

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .background { GFWindowProbe().allowsHitTesting(false) }
            #endif
            .background {
                GeometryReader { proxy in
                    let _ = hingeMoves
                    let folds = GFTabletop.folds(proxy)
                    let split = GFTabletopLayout.split(size: proxy.size, folds: folds).map {
                        GFTabletopFrames(video: $0.video, panel: $0.panel, bottomInset: proxy.safeAreaInsets.bottom)
                    }
                    Color.clear
                        .onChange(of: split, initial: true) { _, value in
                            frames = value
                            GFTabletop.log(GFTabletop.describe(folds: folds, size: proxy.size, split: value))
                        }
                        .onChange(of: !folds.isEmpty, initial: true) { _, open in
                            GFTabletop.shared.foldChanged(partlyOpen: open)
                        }
                        .onDisappear { GFTabletop.shared.readerGone() }
                }
                .ignoresSafeArea()
            }
            .modifier(GFHingeMoves(count: $hingeMoves))
            #if os(iOS)
                // which way up the phone is held only reaches UIDevice while someone asks for it; the lock asks it
                // whether the phone stands upright (PlayerOrientationLock.gfHeld)
                .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
                .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
            #endif
    }
}

/// Counts the hinge's status changes and passes on its angle (iOS 27.1, builds with Xcode 27.1).
private struct GFHingeMoves: ViewModifier {
    @Binding var count: Int

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS) && GF_FOLD_API
            if #available(iOS 27.1, *) {
                content.onHingeChange { old, new in
                    GFTabletop.shared.hingeMoved(degrees: new.hinge?.angle.degrees,
                                                 partlyOpen: new.hinge?.status == .partiallyOpen)
                    if old.hinge?.status != new.hinge?.status {
                        count &+= 1
                        // and again a moment later: iOS may report the fold region just after the hinge's status
                        // (the angle's changes used to read it again; they no longer do)
                        Task { @MainActor in
                            for wait in [300, 700] {
                                try? await Task.sleep(for: .milliseconds(wait))
                                count &+= 1
                            }
                        }
                        let status = new.hinge.map { hinge -> String in
                            let state = hinge.status == .partiallyOpen ? "partly open"
                                : hinge.status == .fullyOpen ? "fully open"
                                : hinge.status == .closed ? "closed" : "other"
                            return "\(state), \(Int(hinge.angle.degrees))°"
                        } ?? "none"
                        GFTabletop.log("hinge \(status)")
                    }
                }
            } else {
                content
            }
        #else
            content
        #endif
    }
}

/// Below the fold, over Apple's mirror of the video (`gfTabletopPicture`): what makes it the glow Netflix draws under
/// its controls, in Video.js's recreation (videojs.org/blog/iphone-duo-web-development: `opacity: 0.35`, a mask fading
/// to transparent 80% of the way from the fold). The crease stays black (Georgs, 24 Oct: on Netflix it "faintly starts
/// only at the top of the bottom screen"); below it black over the mirror from 65% to whole where the reflection has
/// faded out, which follows the hinge (`GFTabletopLayout.reflectionFadeEnd`). A tap here reaches the player: it brings
/// the controls back.
struct GFVideoReflection: View {
    /// The picture above and this view (the panel), in the whole screen's coordinates.
    let picture: CGRect
    let area: CGRect

    var body: some View {
        let crease = max(0, area.minY - picture.maxY)
        Color.clear
            .overlay {
                #if canImport(UIKit)
                    GFReflectionFade(pictureHeight: picture.height)
                        .allowsHitTesting(false)
                #endif
            }
            .overlay(alignment: .top) {
                Color.black.frame(height: crease).offset(y: -crease).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}

#if canImport(UIKit)
    private struct GFReflectionFade: UIViewRepresentable {
        let pictureHeight: CGFloat

        func makeUIView(context _: Context) -> GFReflectionFadeView {
            GFReflectionFadeView()
        }

        func updateUIView(_ view: GFReflectionFadeView, context _: Context) {
            view.pictureHeight = pictureHeight
        }
    }

    /// The fade as one Core Animation gradient, its end moved with the hinge from a display link, with no implicit
    /// animation: no SwiftUI view is redrawn or animated for it, so nothing it does competes with KSPlayer, which draws
    /// the video from the main thread too (Georgs, 29 Oct, on build 82: moving the hinge, the video "starts to stutter"
    /// and then "speeds up to get back with audio"; build 82 animated the reflection with SwiftUI at every refresh).
    /// Its display link pauses once the fade has caught up, and wakes when the hinge moves (`GFTabletop.hingeChanged`),
    /// the panel's size or the picture's height changes: woken every frame for nothing, it took the main thread
    /// KSPlayer draws on, and held a ProMotion screen at 60 Hz.
    final class GFReflectionFadeView: UIView {
        var pictureHeight: CGFloat = 0 {
            didSet { if pictureHeight != oldValue { wake() } }
        }

        /// How quickly the fade catches up with the hinge, which reports at the system's pace: about 1 / `followRate`
        /// seconds behind it, its steps smoothed.
        private static let followRate: Double = 30

        private let fade = CAGradientLayer()
        private var link: CADisplayLink?
        private var end: CGFloat?
        private var lastTick: CFTimeInterval?
        private var told = false

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            fade.colors = [UIColor.black.withAlphaComponent(1 - GFTabletopLayout.reflectionStrength).cgColor,
                           UIColor.black.cgColor]
            fade.startPoint = CGPoint(x: 0.5, y: 0)
            fade.endPoint = CGPoint(x: 0.5, y: 1)
            // nothing animates by itself: the fade follows the hinge tick by tick
            fade.actions = ["endPoint": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            layer.addSublayer(fade)
            NotificationCenter.default.addObserver(self, selector: #selector(wake), name: GFTabletop.hingeChanged,
                                                   object: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            fade.frame = bounds
            end = nil // a new size takes the hinge's fade at once
            wake()
        }

        /// Follows the hinge again, from a standing start (no catch-up step for the time it was paused).
        @objc private func wake() {
            lastTick = nil
            link?.isPaused = false
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            lastTick = nil
            guard window != nil else {
                end = nil
                return
            }
            let fresh = CADisplayLink(target: GFFadeTick(self), selector: #selector(GFFadeTick.tick(_:)))
            fresh.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            fresh.add(to: .main, forMode: .common)
            link = fresh
        }

        /// Each refresh: the fade's end a step nearer the hinge's.
        fileprivate func tick(at now: CFTimeInterval) {
            let height = bounds.height
            guard height > 0, pictureHeight > 0 else { return }
            let target = GFTabletopLayout.reflectionFadeEnd(hingeDegrees: GFTabletop.shared.hingeDegrees,
                                                            pictureHeight: pictureHeight, panelHeight: height)
            let elapsed = lastTick.map { min(now - $0, 0.1) } ?? 0
            lastTick = now
            var next = end.map { $0 + (target - $0) * CGFloat(1 - exp(-Self.followRate * elapsed)) } ?? target
            if abs(target - next) < 0.5 { next = target } // settled: no more steps too small to see
            guard next != end else {
                link?.isPaused = true // caught up: nothing to do until something wakes it
                return
            }
            end = next
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.endPoint = CGPoint(x: 0.5, y: next / height)
            CATransaction.commit()
            if !told {
                told = true
                GFTabletop.log("reflection: Apple's mirror, faded out \(Int(next)) of \(Int(height)) pt down the panel")
            }
        }
    }

    /// The display link's target, holding the fade weakly (a display link keeps its target).
    private final class GFFadeTick: NSObject {
        weak var view: GFReflectionFadeView?

        init(_ view: GFReflectionFadeView) {
            self.view = view
        }

        @objc func tick(_ link: CADisplayLink) {
            guard let view else { return link.invalidate() }
            view.tick(at: link.timestamp)
        }
    }
#endif

extension KSPlayerEngineView {
    /// Where the picture goes while the player is split: standing on the fold (`GFTabletopLayout.picture`).
    var gfPicture: CGRect? {
        gfTabletop.map { GFTabletopLayout.picture(in: $0.video, aspect: gfReflection.videoAspect) }
    }

    /// The picture's shape while the player is split (only KSMEPlayer), four times a second, so the picture stands on
    /// the fold from its first frame and takes a new channel's shape as it starts. Nothing once the player is whole
    /// again. (The reflection below is Apple's mirror of the video itself: `gfTabletopPicture`.)
    func gfFollowReflection() async {
        guard gfTabletop != nil else { return }
        let coordinator = coordinator
        while !Task.isCancelled {
            let frame = (coordinator.playerLayer?.player as? KSMEPlayer)?.videoOutput?.pixelBuffer
            gfReflection.setAspect(frame.flatMap(GFReflection.aspect(of:))) // known before the black cover lifts
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
