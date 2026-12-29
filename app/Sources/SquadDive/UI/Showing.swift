import AppKit
import AVFoundation
import SwiftUI

// The tour: a few pages after the first run, each a short recording of the app with a line under it that says what to click or hold.
// It plays by itself, can be skipped, and opens again from Settings and the dock's menu.

/// One page: what is shown, and what the line under it says.
struct TourPage: Equatable {
    /// A piece of the line: words, a key drawn as a key, or one of the dock's buttons drawn as it looks there.
    enum Piece: Equatable { case words(String), key(String), button(LineIcon.Name) }
    /// The recording's name in the app's Tour folder.
    let film: String
    /// What to do.
    let line: [Piece]
    /// What comes after.
    let then: String
    /// The recording's width for a height of one. It is shown whole, so the page needs its shape.
    let wide: Double
    /// Where to look first in the recording, from its top left, 0...1.
    var spot: UnitPoint?
    /// The seconds of the recording in which the line's key is held down.
    var held: ClosedRange<Double>?

    /// The largest size of this shape that fits the box, nothing cut off.
    func fitted(in box: CGSize) -> CGSize {
        wide >= box.width / box.height ? CGSize(width: box.width, height: box.width / wide) : CGSize(width: box.height * wide, height: box.height)
    }
}

/// The pages and which one is open.
struct TourDeck: Equatable {
    let pages: [TourPage]
    private(set) var at = 0

    var page: TourPage { pages[at] }
    var isLast: Bool { at == pages.count - 1 }

    /// False on the last page: there is nothing after it.
    mutating func next() -> Bool {
        guard !isLast else { return false }
        at += 1
        return true
    }
    mutating func back() { at = max(0, at - 1) }
    mutating func go(to page: Int) { at = min(max(0, page), pages.count - 1) }

    /// The recordings are the ones on squaddive.com, whole.
    static let standard = TourDeck(pages: [
        TourPage(film: "talk", line: [.words("Click"), .button(.live), .words("Live on the dock, or hold"), .key("right ⌥")],
                 then: "Then say their names and what you need.", wide: 1600.0 / 938, spot: UnitPoint(x: 0.941, y: 0.568)),
        TourPage(film: "drop", line: [.words("Drag an agent off the dock onto a file, folder, window or app")],
                 then: "Then say or type what to do there.", wide: 1280.0 / 850),
        TourPage(film: "group", line: [.words("Hold"), .key("⇧"), .words("and drag agents off the dock to group them")],
                 then: "Then drop the group on a file, folder, window or app.", wide: 1280.0 / 850, held: 0...2.3),
        TourPage(film: "board", line: [.words("Click"), .button(.board), .words("Board, the first button on the dock")],
                 then: "Then ask for any widget, and an agent builds it.", wide: 1360.0 / 1000, spot: UnitPoint(x: 0.062, y: 0.087)),
        TourPage(film: "learn", line: [.words("Click"), .button(.learn), .words("Watch and learn on the dock, or press"), .key("⌃⌥W")],
                 then: "Then do the task once and name it. Any agent can do it from then on.", wide: 1280.0 / 850, spot: UnitPoint(x: 0.038, y: 0.619)),
    ])
}

@MainActor
final class Showing: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = Showing()

    @Published private(set) var deck = TourDeck.standard
    @Published private(set) var shown = false
    /// How long the open page's recording has played, and how long it is.
    @Published private(set) var seconds = 0.0
    @Published private(set) var length = 0.0

    private(set) var window: NSWindow?
    private var players: [AVPlayer] = []
    private var watch: (AVPlayer, Any)?
    private var ended: NSObjectProtocol?
    private var turning: Task<Void, Never>?

    private static var d: UserDefaults { .standard }
    private static let seen = "tour.seen"
    static var folder: URL? {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("Tour"), FileManager.default.fileExists(atPath: r.path) else { return nil }
        return r
    }
    /// Once, and only where the recordings are: a run from the build folder has none.
    static var isDue: Bool { !d.bool(forKey: seen) && folder != nil }

    var player: AVPlayer? { players.indices.contains(deck.at) ? players[deck.at] : nil }
    var played: Double { length > 0 ? min(1, seconds / length) : 0 }

    /// After the first run.
    func offer() { if Self.isDue { show() } }

    func show() {
        guard window == nil else { window?.makeKeyAndOrderFront(nil); return }
        deck = .standard; seconds = 0; length = 0
        players = deck.pages.map { page in
            let p = Self.folder.map { AVPlayer(url: $0.appendingPathComponent(page.film + ".mp4")) } ?? AVPlayer()
            p.isMuted = true; p.actionAtItemEnd = .pause
            return p
        }
        let size = TourView.size
        let w = TourWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.tour = self
        w.isReleasedWhenClosed = false; w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.level = .floating; w.isMovableByWindowBackground = true; w.animationBehavior = .none
        w.delegate = self
        w.contentView = NSHostingView(rootView: TourView(tour: self))
        if let v = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame {
            w.setFrameOrigin(NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2 + 20))
        }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        withAnimation(Motion.allowed ? Motion.window : .easeOut(duration: 0.15)) { shown = true }
        play()
    }

    /// Skipped or finished: either way it has been seen.
    func close() {
        guard window != nil, shown else { return }
        Self.d.set(true, forKey: Self.seen)
        halt()
        withAnimation(.easeOut(duration: 0.2)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in self?.window?.close() }
    }

    func next() {
        var d = deck
        guard d.next() else { close(); return }
        turn(to: d)
    }
    func back() { var d = deck; d.back(); turn(to: d) }
    func go(to page: Int) { var d = deck; d.go(to: page); turn(to: d) }

    private func turn(to d: TourDeck) {
        guard d.at != deck.at else { return }
        halt()
        withAnimation(Motion.allowed ? .easeOut(duration: 0.4) : .easeOut(duration: 0.15)) { deck = d; seconds = 0 }
        play()
    }

    private func halt() {
        turning?.cancel(); turning = nil
        if let (p, token) = watch { p.removeTimeObserver(token) }
        watch = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = nil
        players.forEach { $0.pause() }
    }

    private func play() {
        guard let p = player else { return }
        seconds = 0
        p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        let token = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                self?.seconds = max(0, t.seconds)
            }
        }
        watch = (p, token)
        Task { [weak self] in
            let all = (try? await p.currentItem?.asset.load(.duration))?.seconds ?? 0
            if self?.player === p { self?.length = all }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.over() }
        }
        p.play()
    }

    /// A recording has played through: the next page comes by itself, and the last one waits.
    private func over() {
        seconds = length
        guard !deck.isLast else { return }
        turning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            if !Task.isCancelled { self?.next() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        halt()
        players = []; window = nil; shown = false
    }

    // MARK: Pictures

    /// Holds one page still at a moment of its recording.
    func pose(_ page: Int, at second: Double) async {
        if window == nil { show() }
        halt()
        var d = deck; d.go(to: page); deck = d
        shown = true
        length = (try? await player?.currentItem?.asset.load(.duration))?.seconds ?? 0
        await player?.seek(to: CMTime(seconds: second, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        seconds = second
    }
}

private final class TourWindow: NSWindow {
    weak var tour: Showing?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 123: tour?.back()
        case 124, 36, 76, 49: tour?.next()
        case 53: tour?.close()
        default: super.keyDown(with: e)
        }
    }
}

// MARK: View

struct TourView: View {
    @ObservedObject var tour: Showing

    private static let film = CGSize(width: 772, height: 515), margin: CGFloat = 64
    static let size = NSSize(width: film.width + 28 + margin * 2, height: 14 + film.height + 88 + 38 + 16 + margin * 2)

    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }
    private static let surface = Color.adaptive(light: NSColor(srgbRed: 0.984, green: 0.984, blue: 0.980, alpha: 1), dark: NSColor(srgbRed: 0.106, green: 0.106, blue: 0.118, alpha: 1))

    var body: some View {
        let still = tour.shown || !Motion.allowed
        VStack(spacing: 0) {
            films
            lines.frame(height: 88)
            ZStack {
                HStack {
                    Button("Skip") { tour.close() }.buttonStyle(TourQuiet()).help("Close the tour")
                    Spacer()
                    Button(tour.deck.isLast ? "Start" : "Next") { tour.next() }.buttonStyle(TourGo())
                }
                dots
            }
            .frame(height: 38).padding(.horizontal, 6)
        }
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 16, trailing: 14))
        .background(card.fill(Self.surface).shadow(color: .black.opacity(0.34), radius: 34, y: 18))
        .overlay(card.strokeBorder(DS.lineStrong, lineWidth: 0.5))
        .scaleEffect(still ? 1 : 0.94).offset(y: still ? 0 : 14).opacity(tour.shown ? 1 : 0)
        .padding(Self.margin)
        .accessibilityElement(children: .contain).accessibilityLabel("How SquadDive works")
    }

    private var films: some View {
        let frame = RoundedRectangle(cornerRadius: 15, style: .continuous), size = tour.deck.page.fitted(in: Self.film)
        return ZStack {
            Color.black
            if let p = tour.player {
                Film(player: p).id(tour.deck.at)
                    .transition(Motion.allowed ? .asymmetric(insertion: .opacity.combined(with: .offset(x: 22)), removal: .opacity.combined(with: .offset(x: -22))) : .opacity)
            }
            if let spot = tour.deck.page.spot { Spot(seconds: tour.seconds).position(x: spot.x * size.width, y: spot.y * size.height) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(frame).overlay(frame.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .frame(width: Self.film.width, height: Self.film.height)
        .accessibilityHidden(true)
    }

    private var lines: some View {
        let page = tour.deck.page
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                ForEach(Array(page.line.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .words(let w): Text(w)
                    case .key(let k): TourKey(label: k, down: page.held?.contains(tour.seconds) ?? false)
                    case .button(let icon): LineIcon(icon, size: 15).foregroundStyle(DS.ink).frame(width: 30, height: 30).background(Circle().fill(DS.ink.opacity(0.09)))
                    }
                }
            }
            .font(.system(size: 18, weight: .medium)).tracking(-0.3).foregroundStyle(DS.ink)
            Text(page.then).font(.system(size: 14.5)).foregroundStyle(DS.ink2)
        }
        .lineLimit(1).fixedSize()
        .id(tour.deck.at).transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(tour.deck.pages.indices, id: \.self) { i in
                let on = i == tour.deck.at
                Capsule().fill(DS.ink.opacity(i < tour.deck.at ? 0.5 : 0.2))
                    .overlay(alignment: .leading) { if on { Capsule().fill(DS.ink).frame(width: max(7, 22 * tour.played)) } }
                    .frame(width: on ? 22 : 7, height: 7).clipShape(Capsule())
                    .contentShape(Rectangle().inset(by: -6)).onTapGesture { tour.go(to: i) }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: tour.deck.at)
        .accessibilityElement().accessibilityLabel("Page \(tour.deck.at + 1) of \(tour.deck.pages.count)")
    }
}

/// A key as it is on the keyboard, pressed while the recording holds it.
private struct TourKey: View {
    let label: String
    let down: Bool
    var body: some View {
        let key = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Text(label).font(.system(size: label.count > 1 ? 13.5 : 15, weight: .semibold)).tracking(0).foregroundStyle(down ? .white : DS.ink)
            .padding(.horizontal, label.count > 1 ? 10 : 0).frame(minWidth: 32).frame(height: 29)
            .background {
                if down { key.fill(DS.accent) }
                else { key.fill(DS.lineStrong).offset(y: 2); key.fill(DS.tile); key.strokeBorder(DS.lineStrong, lineWidth: 0.5) }
            }
            .offset(y: down ? 2 : 0)
            .animation(Motion.snap, value: down)
    }
}

/// A ring round what the line is about, for the first moments of a page.
private struct Spot: View {
    let seconds: Double
    var body: some View {
        let t = seconds - 0.2, on = t >= 0 && t < 2.4
        let beat = t.truncatingRemainder(dividingBy: 0.8) / 0.8
        ZStack {
            Circle().strokeBorder(.white.opacity(on ? 0.9 * (1 - beat) : 0), lineWidth: 2).frame(width: 46 + 34 * beat, height: 46 + 34 * beat)
            Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 46, height: 46).shadow(color: .black.opacity(0.45), radius: 5)
                .opacity(on ? min(1, t / 0.2, (2.4 - t) / 0.3) : 0)
        }
        .allowsHitTesting(false)
    }
}

private struct Film: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> FilmView { FilmView(player: player) }
    func updateNSView(_ v: FilmView, context: Context) {}
}

final class FilmView: NSView {
    init(player: AVPlayer) {
        super.init(frame: .zero)
        wantsLayer = true
        (layer as? AVPlayerLayer)?.player = player
    }
    required init?(coder: NSCoder) { nil }
    override func makeBackingLayer() -> CALayer {
        let l = AVPlayerLayer()
        l.videoGravity = .resizeAspectFill
        return l
    }
}

private struct TourGo: ButtonStyle {
    private static let ink = Color.adaptive(light: .white, dark: NSColor(srgbRed: 0.063, green: 0.075, blue: 0.122, alpha: 1))
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 14.5, weight: .medium)).tracking(-0.3).foregroundStyle(Self.ink)
            .padding(.horizontal, 22).frame(minWidth: 86).frame(height: 38)
            .background(Capsule().fill(DS.ink))
            .scaleEffect(c.isPressed ? 0.97 : 1).animation(Motion.snap, value: c.isPressed).contentShape(Capsule())
    }
}

private struct TourQuiet: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 14, weight: .medium)).tracking(-0.2).foregroundStyle(hover ? DS.ink : DS.ink2)
            .padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle()).onHover { hover = $0 }
    }
}
