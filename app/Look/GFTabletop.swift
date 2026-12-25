import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import KSPlayer
import OSLog
import QuartzCore
import SwiftUI
import VideoToolbox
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
    static let settle: Duration = .milliseconds(600)
    /// How far the phone is open, in degrees (assumed 0 closed, 180 flat; Apple does not say), nil until iOS tells:
    /// the reflection's length follows it (`GFTabletopLayout.reflectionStretch`). Read by the glow each frame.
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
    }

    func hingeMoved(degrees: Double?, partlyOpen: Bool) {
        #if GF_DEMO
            if GFDemo.hinge != nil { return }
        #endif
        guard partlyOpen else { return }
        hingeDegrees = degrees
        hingeLately = .now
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

    /// A line in Lume's diagnostic report ("Duo fold: ..."): what iOS reported and what the player did with it. Also
    /// in the live log (`GFLiveLog`), which reaches the server (Georgs, 4 Dec, on build 150's freeze while the hinge
    /// moved: the diagnostic report stays on the phone).
    static func log(_ text: String) {
        Logger.player.info("\("Duo fold: " + text, privacy: .public)")
        GFLiveLog.note("Duo fold: " + text)
        #if GF_DEMO
            GFDemo.logTabletop(text)
        #endif
    }

    /// What happens many times a second while the hinge moves, told as one line (`log`) three seconds after it begins:
    /// how often, the worst and the sum, and the hinge's angle then.
    enum Tally {
        /// The main thread, which also draws the video, held up the glow's display link (value: milliseconds).
        case mainThreadHeldUp
        /// iOS moved the fold region by less than `GFTabletopLayout.foldSlack` and the player kept its layout until
        /// the hinge stood still (value: points).
        case foldMoved
        /// iOS's fold region went for a moment and the player kept its layout until the hinge stood still.
        case foldGone
        /// KSPlayer dropped video frames to catch up with the sound (value: frames).
        case framesDropped
        /// KSPlayer dropped video packets up to the next keyframe, the picture standing still meanwhile
        /// (value: packets).
        case packetsDropped

        func line(count: Int, worst: Double, sum: Double, hinge: String) -> String? {
            switch self {
            case .mainThreadHeldUp:
                "main thread held up \(count) times, \(Int(sum)) ms in all, longest \(Int(worst)) ms (hinge \(hinge))"
            case .foldMoved:
                "fold region moved \(count) times, up to \(Int(worst.rounded())) pt; the player kept its layout "
                    + "(hinge \(hinge))"
            case .foldGone:
                "fold region gone \(count) times for a moment; the player kept its layout (hinge \(hinge))"
            case .framesDropped:
                // a few now and then are KSPlayer's usual catching up
                sum < 10 ? nil : "video dropped \(Int(sum)) frames to catch up with the sound (hinge \(hinge))"
            case .packetsDropped:
                "video dropped \(Int(sum)) packets to the next keyframe, the picture standing still meanwhile "
                    + "(hinge \(hinge))"
            }
        }

        /// Told only while the hinge moves or just after (`hingeLately`): the main thread and KSPlayer's catching up
        /// have other causes too, which would fill the live log every few seconds.
        var onlyWithTheHinge: Bool {
            self == .mainThreadHeldUp || self == .framesDropped
        }
    }

    /// When the hinge last reported an angle while the phone was partly open.
    @ObservationIgnored private var hingeLately: ContinuousClock.Instant?
    @ObservationIgnored private var tallies: [Tally: (count: Int, worst: Double, sum: Double)] = [:]

    func tally(_ kind: Tally, _ value: Double) {
        if kind.onlyWithTheHinge, hingeLately.map({ ContinuousClock.now - $0 > .seconds(10) }) ?? true { return }
        let now = tallies[kind]
        tallies[kind] = ((now?.count ?? 0) + 1, max(now?.worst ?? 0, value), (now?.sum ?? 0) + value)
        guard now == nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.tell(kind)
        }
    }

    private func tell(_ kind: Tally) {
        guard let told = tallies.removeValue(forKey: kind) else { return }
        let hinge = hingeDegrees.map { "\(Int($0.rounded()))°" } ?? "no angle"
        if let line = kind.line(count: told.count, worst: told.worst, sum: told.sum, hinge: hinge) { Self.log(line) }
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

#if GF_DEMO
    extension GFTabletop {
        /// Probe builds: everything a reader sees.
        static func probe(_ proxy: GeometryProxy) -> String {
            var regions = "no api"
            #if os(iOS) && GF_FOLD_API
                if #available(iOS 27.1, *) {
                    regions = proxy.reservedRegions(kind: .division, options: .includeInactive)
                        .map { "\(text($0.frame))\($0.isActive ? " ACTIVE" : " inactive")" }.joined(separator: "; ")
                }
                let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                regions += " | interface \(scene?.effectiveGeometry.interfaceOrientation.rawValue ?? -1)"
                    + " device \(UIDevice.current.orientation.rawValue)"
                    + " window \(text(scene?.keyWindow?.bounds ?? .zero))"
            #endif
            let insets = proxy.safeAreaInsets
            return "size \(Int(proxy.size.width))x\(Int(proxy.size.height)) at \(text(proxy.frame(in: .global))) insets "
                + "\(Int(insets.top)),\(Int(insets.leading)),\(Int(insets.bottom)),\(Int(insets.trailing)) regions [\(regions)]"
        }
    }
#endif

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

    /// The two areas, as `GFTabletopLayout` works them out.
    var split: GFTabletopLayout.Split {
        GFTabletopLayout.Split(video: video, panel: panel)
    }
}

/// What the reflection shows, kept out of the player's own state (a change redraws only the reflection, not the
/// player, whose open menus would flicker and drop taps): the player's frames live when they are pixel buffers, as from
/// hardware decoding and 8-bit software decoding (Georgs, 24 Oct: once a second "is like 2 fps", Netflix's moves with
/// the picture); otherwise (10-bit software decoding) a picture about once a second, each dissolving into the next.
/// The glow (`GFGlowView`) reads what it shows at every screen refresh; only the picture's shape redraws the player.
@MainActor
@Observable
final class GFReflection {
    @ObservationIgnored private(set) var image: CGImage?
    /// Changes with every picture, for the dissolve.
    @ObservationIgnored private(set) var number = 0
    /// The player's frames are pixel buffers: the mirror shows them.
    @ObservationIgnored private(set) var isLive = false
    /// The frame the player shows now, for the glow.
    @ObservationIgnored var currentFrame: () -> PixelBufferProtocol? = { nil }
    /// The picture's shape (width over height as shown), nil until a frame tells: the picture stands on the fold with
    /// its reflection under it (`GFTabletopLayout.picture`).
    private(set) var videoAspect: CGFloat?

    func setLive(_ live: Bool) {
        guard live != isLive else { return }
        isLive = live
        if live { image = nil } // no stale picture shows when the live mirror ends
    }

    func show(_ next: CGImage?) {
        image = next
        number &+= 1
    }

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
    /// The player's controls across the whole width, as the picture is, on an upright screen with a column at its side
    /// (the iPhone Duo's outer screen: `GFTabletopLayout.controlsUseWholeWidth`). Their own margins keep them off the
    /// edge; the top row leaves the column's top, where the camera is, clear (`GFTabletop.topButtonsOnTheLeft`).
    func gfControlsBesideSideColumn() -> some View {
        modifier(GFSideColumnWidth())
    }
}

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
    /// A fold read that waits for the hinge to stand still (`GFTabletopLayout.waitsForStillHinge`), laid out then.
    @State private var settling = GFFoldSettling()
    /// How long the hinge stands still before the fold read last is laid out: as long as `GFTabletop` waits before
    /// the end of a fold counts.
    private static let still: Duration = .milliseconds(600)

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
                        #if GF_DEMO
                        .onChange(of: GFTabletop.probe(proxy), initial: true) { _, seen in
                            GFTabletop.log("PROBE player: \(seen)")
                        }
                        #endif
                        .onChange(of: split, initial: true) { _, value in
                            settling.task?.cancel()
                            settling.task = nil
                            let told = GFTabletop.describe(folds: folds, size: proxy.size, split: value)
                            // the fold region moving a little with the hinge, or gone for a moment: the player keeps
                            // its layout until the hinge stands still, as laying it all out again at every step can
                            // hold up the main thread, which draws the video too (GFTabletopLayout.foldSlack)
                            if let shown = frames, (value?.bottomInset ?? shown.bottomInset) == shown.bottomInset,
                               GFTabletopLayout.waitsForStillHinge(shown: shown.split, read: value?.split,
                                                                   size: proxy.size) {
                                if let value,
                                   let moved = GFTabletopLayout.foldMove(from: shown.split, to: value.split) {
                                    GFTabletop.shared.tally(.foldMoved, Double(moved))
                                } else {
                                    GFTabletop.shared.tally(.foldGone, 1)
                                }
                                let laidOut = $frames
                                settling.task = Task {
                                    try? await Task.sleep(for: Self.still)
                                    guard !Task.isCancelled, laidOut.wrappedValue != value else { return }
                                    laidOut.wrappedValue = value
                                    GFTabletop.log(told + ", the hinge still")
                                }
                                return
                            }
                            frames = value
                            GFTabletop.log(told)
                        }
                        .onChange(of: !folds.isEmpty, initial: true) { _, open in
                            GFTabletop.shared.foldChanged(partlyOpen: open)
                        }
                        .onDisappear {
                            settling.task?.cancel()
                            GFTabletop.shared.readerGone()
                        }
                }
                .ignoresSafeArea()
            }
            // on a view of its own rather than round the player: its updates come many times a second while the hinge
            // moves (Apple: "at a pace the system sets"), and none of the player hangs from them
            .background {
                Color.clear
                    .modifier(GFHingeMoves(count: $hingeMoves))
                    .allowsHitTesting(false)
            }
            #if os(iOS)
                // which way up the phone is held only reaches UIDevice while someone asks for it; the lock asks it
                // whether the phone stands upright (PlayerOrientationLock.gfHeld)
                .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
                .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
            #endif
    }
}

#if os(iOS)
    extension View {
        /// Tells Lume 3.6's portrait player whether the phone stands half folded (`GFTabletopLayout.standsUp`), so it
        /// gives the video the whole screen, where `gfReadsFold` splits it. Goes on the container round the video and
        /// the pane under it: beside a pane the video's own reader measures only the small picture at the top, which
        /// the fold never crosses (build 164: the guide took the lower half, Georgs, 23 Dec).
        func gfReadsStoodUp(into stoodUp: Binding<Bool>) -> some View {
            modifier(GFStoodUpReader(stoodUp: stoodUp))
        }
    }

    private struct GFStoodUpReader: ViewModifier {
        @Binding var stoodUp: Bool
        /// The hinge's status changed, so the fold is read again though the screen's size stays the same.
        @State private var hingeMoves = 0
        @State private var settling = GFFoldSettling()

        func body(content: Content) -> some View {
            content
                .background {
                    GeometryReader { proxy in
                        let _ = hingeMoves
                        let stands = GFTabletopLayout.standsUp(folds: GFTabletop.folds(proxy))
                        Color.clear
                            #if GF_DEMO
                            .onChange(of: GFTabletop.probe(proxy), initial: true) { _, seen in
                                GFTabletop.log("PROBE container: \(seen)")
                            }
                            #endif
                            .onChange(of: stands, initial: true) { _, stands in
                                settling.task?.cancel()
                                settling.task = nil
                                if stands {
                                    stoodUp = true
                                } else if stoodUp {
                                    // the fold may go for a moment while the hinge moves: no guide flashing up then
                                    settling.task = Task {
                                        try? await Task.sleep(for: GFTabletop.settle)
                                        guard !Task.isCancelled else { return }
                                        stoodUp = false
                                    }
                                }
                            }
                            .onDisappear { settling.task?.cancel() }
                    }
                    .ignoresSafeArea()
                }
                .background {
                    Color.clear
                        .modifier(GFHingeMoves(count: $hingeMoves, tells: false))
                        .allowsHitTesting(false)
                }
        }
    }
#endif

/// The fold reader's wait for a still hinge.
@MainActor
private final class GFFoldSettling {
    var task: Task<Void, Never>?
}

/// Counts the hinge's status changes and passes on its angle (iOS 27.1, builds with Xcode 27.1).
private struct GFHingeMoves: ViewModifier {
    @Binding var count: Int
    /// Whether this one passes on the angle and logs: the player's own reader does, the container's only counts.
    var tells = true

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS) && GF_FOLD_API
            if #available(iOS 27.1, *) {
                content.onHingeChange { old, new in
                    if tells {
                        GFTabletop.shared.hingeMoved(degrees: new.hinge?.angle.degrees,
                                                     partlyOpen: new.hinge?.status == .partiallyOpen)
                    }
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
                        guard tells else { return }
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

/// Under the split player's crease: a glow of the picture's colours, the way Netflix draws one under its controls. No
/// Apple API draws it (Apple's iPhone Duo documentation, sessions and frameworks have nothing for it), so this is
/// Video.js's recreation of Netflix's (videojs.org/blog/iphone-duo-web-development: a tiny copy of each frame,
/// `scale: 1 -1`, `filter: blur(24px)`, `opacity: 0.35`, a mask fading to transparent 80% of the way from the fold),
/// done on the tiny picture and shown by one Core Animation layer (`GFGlowView`). The crease above stays black, and the
/// glow's length follows the hinge (Georgs, 28 Oct, after builds 74 and 75's hand-made mirror: "build it with
/// documentation that has already proven to work ... something a bit more robust").
struct GFVideoReflection: View {
    let reflection: GFReflection
    /// The picture above and this view, in the whole screen's coordinates.
    let picture: CGRect
    let area: CGRect

    var body: some View {
        Color.black
            .overlay {
                #if canImport(UIKit)
                    // the picture's place across this view, and its size
                    GFGlowLayer(reflection: reflection, picture: picture.offsetBy(dx: -area.minX, dy: 0))
                        .allowsHitTesting(false)
                #endif
            }
            .clipped()
            .contentShape(Rectangle()) // a tap here reaches the player: it brings the controls back
    }
}

#if canImport(UIKit)
    private struct GFGlowLayer: UIViewRepresentable {
        let reflection: GFReflection
        let picture: CGRect

        func makeUIView(context _: Context) -> GFGlowView {
            GFGlowView(reflection: reflection)
        }

        func updateUIView(_ view: GFGlowView, context _: Context) {
            view.reflection = reflection
            view.picture = picture
        }
    }

    /// The glow as one Core Animation layer: its picture (`GFGlowImage`, blurred and faded) set when the player's
    /// frame changes, its stretch with the hinge set as the layer's transform, from a display link, with no implicit
    /// animation. No SwiftUI view is redrawn or animated for it, so nothing it does competes with KSPlayer, which draws
    /// the video from the main thread too (Georgs, 29 Oct, on build 82: moving the hinge, the video "starts to stutter"
    /// and then "speeds up to get back with audio"; build 82 animated the stretch with SwiftUI at every refresh).
    final class GFGlowView: UIView {
        var reflection: GFReflection
        /// The picture above, across this view.
        var picture: CGRect = .zero {
            didSet { if picture != oldValue { placed = nil } }
        }

        /// Video.js's strength for Netflix's glow, standing upright: less as the phone opens and the upper screen casts
        /// less of its light on the lower half (`GFTabletopLayout.glowOpacity`).
        private static let strength: Float = 0.35
        /// How quickly the stretch and strength catch up with the hinge, which reports at the system's pace: about
        /// 1 / `followRate` seconds behind it, its steps smoothed.
        private static let followRate: Double = 30

        private let glow = CALayer()
        private let shrinker = GFFrameShrinker()
        private var link: CADisplayLink?
        private var shown: CGImage?
        private var still = -1
        private var stretch: CGFloat?
        /// The layer's opacity as last set: `strength` times the hinge's share.
        private var opacity: Float?
        private var lastTick: CFTimeInterval?
        /// The display link's previous tick, picture or not: a long gap is the main thread held up, which draws the
        /// video too (`GFTabletop.Tally.mainThreadHeldUp`).
        private var previousTick: CFTimeInterval?
        /// The picture and image size the layer was placed for.
        private var placed: (picture: CGRect, image: CGSize)?

        init(reflection: GFReflection) {
            self.reflection = reflection
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            clipsToBounds = true // the clear border above the fold
            glow.opacity = Self.strength
            glow.contentsGravity = .resize
            glow.magnificationFilter = .linear
            // nothing animates by itself: the stretch follows the hinge tick by tick
            glow.actions = ["contents": NSNull(), "transform": NSNull(), "bounds": NSNull(), "position": NSNull(),
                            "anchorPoint": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
            layer.addSublayer(glow)
            // back from the app switcher or a call: the time away is no hold-up
            NotificationCenter.default.addObserver(self, selector: #selector(cameBack),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @objc private func cameBack() {
            previousTick = nil
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            lastTick = nil
            previousTick = nil
            guard window != nil else {
                shown = nil
                glow.contents = nil
                stretch = nil // back on screen, it takes the hinge's length and strength at once
                opacity = nil
                return
            }
            let fresh = CADisplayLink(target: GFGlowTick(self), selector: #selector(GFGlowTick.tick(_:)))
            fresh.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            fresh.add(to: .main, forMode: .common)
            link = fresh
        }

        /// Each refresh: the newest picture, and the stretch and strength a step nearer the hinge's.
        fileprivate func tick(at now: CFTimeInterval) {
            // three or more refreshes missed (60 a second) while the app is on screen
            if let previousTick, now - previousTick > 0.05, now - previousTick < 2,
               UIApplication.shared.applicationState == .active {
                GFTabletop.shared.tally(.mainThreadHeldUp, (now - previousTick) * 1000)
            }
            previousTick = now
            let live = reflection.isLive
            let image = live ? shrinker.image(for: reflection.currentFrame()?.cvPixelBuffer) : reflection.image
            let number = live ? -1 : reflection.number
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if image !== shown {
                if !live, number != still, shown != nil, image != nil {
                    // a still dissolves into the next
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = 0.8
                    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    glow.add(fade, forKey: "still")
                }
                shown = image
                still = number
                glow.contents = image
            }
            guard let image else { return }
            place(for: image)
            let hinge = GFTabletop.shared.hingeDegrees
            let elapsed = lastTick.map { min(now - $0, 0.1) } ?? 0
            lastTick = now
            let step = 1 - exp(-Self.followRate * elapsed)
            let goal = Self.strength * Float(GFTabletopLayout.glowOpacity(hingeDegrees: hinge))
            var strength = opacity.map { $0 + (goal - $0) * Float(step) } ?? goal
            if abs(goal - strength) < 0.001 { strength = goal } // settled, as the stretch below
            if strength != opacity {
                opacity = strength
                glow.opacity = strength
            }
            let target = GFTabletopLayout.reflectionStretch(hingeDegrees: hinge)
            var length = stretch.map { $0 + (target - $0) * CGFloat(step) } ?? target
            if abs(target - length) < 0.001 { length = target } // settled: no more steps too small to see
            guard length != stretch else { return }
            stretch = length
            // opened past where the mirror shows anything: nothing to draw, and no layer squashed to no height
            let gone = length <= 0
            if glow.isHidden != gone { glow.isHidden = gone }
            if !gone { glow.transform = CATransform3DMakeScale(1, length / GFTabletopLayout.longestStretch, 1) }
        }

        /// The layer across the picture's width, its content's top (the fold's row) at the top of this view, where it
        /// stays as the hinge stretches the glow.
        private func place(for image: CGImage) {
            let size = CGSize(width: image.width, height: image.height)
            guard placed?.picture != picture || placed?.image != size,
                  let spot = GFGlowPlace(image: image, picture: picture.size)
            else { return }
            placed = (picture: picture, image: size)
            glow.anchorPoint = CGPoint(x: 0.5, y: spot.contentTop)
            glow.bounds = CGRect(origin: .zero, size: spot.size)
            glow.position = CGPoint(x: picture.minX + spot.offset.width + spot.size.width / 2, y: 0)
        }
    }

    /// The display link's target, holding the glow weakly (a display link keeps its target).
    private final class GFGlowTick: NSObject {
        weak var view: GFGlowView?

        init(_ view: GFGlowView) {
            self.view = view
        }

        @objc func tick(_ link: CADisplayLink) {
            guard let view else { return link.invalidate() }
            view.tick(at: link.timestamp)
        }
    }
#endif

/// Where the glow's picture goes under the picture above, as long as the longest stretch (the hinge's stretch
/// shortens it): its content across the picture's width from the top of the panel, its blurred border round it.
private struct GFGlowPlace {
    let size: CGSize, offset: CGSize
    /// Where in the image (top 0, bottom 1) its content starts: the fold's row, which stays put as the hinge stretches.
    let contentTop: CGFloat

    init?(image: CGImage, picture: CGSize) {
        let pad = CGFloat(GFGlowImage.padding)
        let content = CGSize(width: CGFloat(image.width) - 2 * pad, height: CGFloat(image.height) - 2 * pad)
        guard content.width > 0, content.height > 0, picture.width > 0, picture.height > 0 else { return nil }
        let across = picture.width / content.width // points a pixel
        let down = picture.height * GFTabletopLayout.longestStretch / content.height
        size = CGSize(width: CGFloat(image.width) * across, height: CGFloat(image.height) * down)
        offset = CGSize(width: -pad * across, height: -pad * down) // the content's top at the top of the panel
        contentTop = pad / CGFloat(image.height)
    }
}

/// The glow's picture: a frame made tiny, upside down (its bottom row first, by the fold), blurred with a clear border
/// round it so its edges fade too, as a blurred element's do on the web (Video.js's `filter: blur(24px)`), and fading
/// in from nothing at the fold and out to clear 80% of the way down (Video.js's mask, eased in at the top), by
/// Accelerate on the tiny picture: the screen then draws the glow with no blur or mask of its own.
nonisolated enum GFGlowImage {
    /// Pixels across the picture: "Same shape as the video, just tiny. The blur hides the low resolution." (Video.js)
    static let width = 64
    /// The clear border, as far as the blur reaches: a tent 2 x 5 + 1 pixels wide spreads a 64-pixel picture about as
    /// far as a 24-point blur spreads it across the Duo's panel.
    static let padding = 5

    /// The glow's picture from a tiny frame's BGRA pixels.
    static func make(bgra base: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let pad = padding, outWidth = width + 2 * pad, outHeight = height + 2 * pad, outRow = outWidth * 4
        var bordered = [UInt8](repeating: 0, count: outRow * outHeight)
        bordered.withUnsafeMutableBytes { target in
            guard let start = target.baseAddress else { return }
            for row in 0 ..< height { // upside down, inside the border, opaque whatever the frame said
                let line = start + (pad + height - 1 - row) * outRow + pad * 4
                memcpy(line, base + row * rowBytes, width * 4)
                for pixel in 0 ..< width { line.storeBytes(of: 255, toByteOffset: pixel * 4 + 3, as: UInt8.self) }
            }
        }
        var blurred = [UInt8](repeating: 0, count: bordered.count)
        let kernel = UInt32(2 * pad + 1), clear: [UInt8] = [0, 0, 0, 0]
        let status = bordered.withUnsafeMutableBytes { source in
            blurred.withUnsafeMutableBytes { target in
                var input = vImage_Buffer(data: source.baseAddress, height: vImagePixelCount(outHeight),
                                          width: vImagePixelCount(outWidth), rowBytes: outRow)
                var output = vImage_Buffer(data: target.baseAddress, height: vImagePixelCount(outHeight),
                                           width: vImagePixelCount(outWidth), rowBytes: outRow)
                return vImageTentConvolve_ARGB8888(&input, &output, nil, 0, 0, kernel, kernel, clear,
                                                   vImage_Flags(kvImageBackgroundColorFill))
            }
        }
        guard status == kvImageNoError else { return nil }
        fade(&blurred, width: outWidth, contentRows: height, rowBytes: outRow)
        guard let provider = CGDataProvider(data: Data(blurred) as CFData) else { return nil }
        return CGImage(width: outWidth, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outRow,
                       space: sRGB, bitmapInfo: bgra, provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// Dims each row of the blurred picture: nothing at the fold, easing in to whole a quarter of the way down, clear
    /// 80% of the way down and below (`GFTabletopLayout.glowStrength`; Georgs, 3 Dec: "gradually ease into the
    /// reflection", where the glow before started whole at the fold, under a hard line). The border above the fold is
    /// clipped off screen. Premultiplied, so all four bytes scale.
    private static func fade(_ pixels: inout [UInt8], width: Int, contentRows: Int, rowBytes: Int) {
        let rows = pixels.count / rowBytes
        for row in padding ..< rows {
            let along = (Double(row - padding) + 0.5) / Double(contentRows)
            let keep = GFTabletopLayout.glowStrength(along: along)
            guard keep < 1 else { continue }
            for index in row * rowBytes ..< row * rowBytes + width * 4 {
                pixels[index] = UInt8((Double(pixels[index]) * keep).rounded())
            }
        }
    }

    /// The glow's picture from a still (10-bit software decoding's).
    static func make(from image: CGImage) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let height = max(2, image.height * width / image.width)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: sRGB, bitmapInfo: bgra.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { return nil }
        return make(bgra: pixels, width: width, height: height, rowBytes: context.bytesPerRow)
    }

    /// BGRA in memory, alpha premultiplied (opaque frames, a clear border).
    private static let bgra = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
        | CGImageAlphaInfo.premultipliedFirst.rawValue)
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
}

/// The player's frames made into the glow's picture (`GFGlowImage`), shrunk first by VideoToolbox, which reads every
/// format KSPlayer decodes into (three-plane 4:2:0 and 10-bit among them) and gives HDR the usual colours, on a queue
/// of its own: the main thread shows the picture and runs the controls, and never waits for it.
/// The glow shows the newest image made, a tick behind the picture at most.
nonisolated final class GFFrameShrinker: @unchecked Sendable {
    /// A frame handed to the queue.
    private struct Frame: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    private let queue = DispatchQueue(label: "lv.georgefeder.lume.glow", qos: .userInitiated)
    /// Guards `latest`, `busy` and `generation`.
    private let lock = NSLock()
    private var latest: CGImage?
    /// A frame is being shrunk: the next waits for a later tick (one at a time).
    private var busy = false
    /// Bumped when the frames stop, so an image still being made then is not shown after.
    private var generation = 0
    /// The main thread's: the frame last handed over.
    private var handedOver: CVPixelBuffer?
    /// The queue's own.
    private var transfer: VTPixelTransferSession?
    private var pool: (buffers: CVPixelBufferPool, width: Int, height: Int)?
    private var told = (made: false, failed: false)

    deinit {
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
    }

    /// The glow's image for the player's frame now: the newest one made, with `frame` handed over to be made next when
    /// it is new. Nil without a frame.
    func image(for frame: CVPixelBuffer?) -> CGImage? {
        guard let frame else {
            handedOver = nil
            lock.withLock {
                latest = nil
                generation &+= 1
            }
            return nil
        }
        if frame !== handedOver, let ticket = claim() {
            handedOver = frame
            let handed = Frame(buffer: frame)
            queue.async { [self] in
                let image = makeImage(from: handed.buffer)
                lock.withLock {
                    if let image, ticket == generation { latest = image }
                    busy = false
                }
            }
        }
        return lock.withLock { latest }
    }

    /// The queue for the next frame, with the generation it belongs to, unless it is busy.
    private func claim() -> Int? {
        lock.withLock {
            guard !busy else { return nil }
            busy = true
            return generation
        }
    }

    /// On `queue`.
    private func makeImage(from frame: CVPixelBuffer) -> CGImage? {
        let sourceWidth = CVPixelBufferGetWidth(frame), sourceHeight = CVPixelBufferGetHeight(frame)
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let width = GFGlowImage.width, height = max(2, sourceHeight * width / sourceWidth & ~1)
        if pool?.width != width || pool?.height != height {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()
            ]
            var made: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
            pool = made.map { (buffers: $0, width: width, height: height) }
        }
        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer)
            if let transfer {
                // keep up with the picture rather than do it best, in the usual colours (an HDR channel's too)
                VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
                VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries,
                                     value: kCVImageBufferColorPrimaries_ITU_R_709_2)
                VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_DestinationTransferFunction,
                                     value: kCVImageBufferTransferFunction_ITU_R_709_2)
            }
        }
        var small: CVPixelBuffer?
        var status: OSStatus = kCVReturnError
        if let pool, let transfer,
           CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool.buffers, &small) == kCVReturnSuccess,
           let small {
            status = VTPixelTransferSessionTransferImage(transfer, from: frame, to: small)
        }
        var image: CGImage?
        if status == noErr, let small, CVPixelBufferLockBaseAddress(small, .readOnly) == kCVReturnSuccess {
            if let pixels = CVPixelBufferGetBaseAddress(small) {
                image = GFGlowImage.make(bgra: pixels, width: CVPixelBufferGetWidth(small),
                                         height: CVPixelBufferGetHeight(small),
                                         rowBytes: CVPixelBufferGetBytesPerRow(small))
            }
            CVPixelBufferUnlockBaseAddress(small, .readOnly)
        }
        tell(image != nil, frame: frame, status: status)
        return image
    }

    /// The diagnostic report hears once that the glow works, and once if a frame could not be shrunk (the first sign
    /// of a broken one on the phone was a silently black reflection).
    private func tell(_ made: Bool, frame: CVPixelBuffer, status: OSStatus) {
        guard made ? !told.made : !told.failed else { return }
        if made { told.made = true } else { told.failed = true }
        let format = GFEnhancePlan.name(of: CVPixelBufferGetPixelFormatType(frame))
        let size = "\(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame))"
        let text = made ? "glow from \(format) frames, \(size)"
            : "glow could not shrink a \(format) frame, \(size) (\(status))"
        Task { @MainActor in GFTabletop.log(text) }
    }
}

extension KSPlayerEngineView {
    /// Where the picture goes while the player is split: standing on the fold (`GFTabletopLayout.picture`).
    var gfPicture: CGRect? {
        gfTabletop.map { GFTabletopLayout.picture(in: $0.video, aspect: gfReflection.videoAspect) }
    }

    /// Keeps the reflection going while the player is split (only KSMEPlayer): its frames live when they are on the
    /// GPU; otherwise the frame on screen about once a second, shrunk off the main thread, only while the stream plays
    /// in the foreground. Also the picture's shape, four times a second, so the picture stands on the fold from its
    /// first frame and takes a new channel's shape as it starts. Nothing once the player is whole again.
    func gfFollowReflection() async {
        guard gfTabletop != nil else {
            gfReflection.currentFrame = { nil }
            gfReflection.setLive(false)
            gfReflection.show(nil)
            return
        }
        let coordinator = coordinator
        gfReflection.currentFrame = { (coordinator.playerLayer?.player as? KSMEPlayer)?.videoOutput?.pixelBuffer }
        var quarters = 0
        var dropped: (frames: UInt32, packets: UInt32)?
        while !Task.isCancelled {
            let player = coordinator.playerLayer?.player as? KSMEPlayer
            let frame = player?.videoOutput?.pixelBuffer
            gfReflection.setAspect(frame.flatMap(GFReflection.aspect(of:))) // known before the black cover lifts
            quarters &+= 1
            // the video falling behind the sound while split, for the live log (a new stream's counts start again)
            if let info = player?.dynamicInfo {
                let now = (frames: info.droppedVideoFrameCount, packets: info.droppedVideoPacketCount)
                if let before = dropped {
                    if now.frames > before.frames {
                        GFTabletop.shared.tally(.framesDropped, Double(now.frames - before.frames))
                    }
                    if now.packets > before.packets {
                        GFTabletop.shared.tally(.packetsDropped, Double(now.packets - before.packets))
                    }
                }
                dropped = now
            }
            if gfDrawn, let player {
                if frame?.cvPixelBuffer != nil {
                    // the mirror follows every frame by itself, and keeps a paused one
                    gfReflection.setLive(true)
                } else if quarters % 4 == 1, isPlaying, Self.gfInForeground,
                          let frame = await player.thumbnailImageAtCurrentTime() {
                    let small = await Task.detached(priority: .utility) { GFGlowImage.make(from: frame) }.value
                    guard !Task.isCancelled else { return }
                    gfReflection.show(small) // the new picture first, then off the live mirror: no stale one between
                    gfReflection.setLive(false)
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private static var gfInForeground: Bool {
        #if canImport(UIKit)
            UIApplication.shared.applicationState == .active
        #else
            true
        #endif
    }
}
