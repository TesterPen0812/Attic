import AppKit
import QuartzCore
import SwiftUI

#if DEBUG || ATTIC_MEASURE
/// Preview and measure builds only (round 11): with `ATTIC_FRAME_MONITOR=1` a display
/// link on the main screen logs every frame the main thread saw to
/// standard output (`ATTIC_FRAME <uptime> <gap ms>`), so an on-screen run
/// driven by synthetic input can be judged frame by frame, before and
/// after a change, without Instruments' hitch template. A frame whose gap
/// is more than one refresh is a frame the main thread missed. Nothing
/// runs without the variable, which is read only in `startIfRequested`.
@MainActor
final class AtticFrameMonitor: NSObject {
    private static var shared: AtticFrameMonitor?
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    static var isRunning: Bool { shared != nil }

    static func startIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment["ATTIC_FRAME_MONITOR"] == "1", shared == nil,
              let screen = NSScreen.main else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let monitor = AtticFrameMonitor()
        let link = screen.displayLink(target: monitor, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        monitor.link = link
        shared = monitor
        print("ATTIC_FRAME_START \(CACurrentMediaTime()) refresh=\(screen.maximumFramesPerSecond)")
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        if let last {
            print(String(format: "ATTIC_FRAME %.4f %.2f", now, (now - last) * 1_000))
        }
        last = now
        LadderCount.flush(now)
    }
}
#endif

// MARK: - Speed ladder (scratch, 30 Nov; branch scratch/speed-ladder-*, never merged)

/// SCRATCH measurement switches for the speed budget ladder. Every cut is a
/// launch-environment knob, `ATTIC_LADDER=<comma list>`, read once and stamped
/// to standard error at launch (`LADDER ...`). With nothing set, every cut is
/// off and the app is the app as built.
///   blur    the top-edge variable blur draws nothing (no blur view, no backdrop layer)
///   bars    every bar and control glass (raised material, control glass, glass containers) drawn as a plain fill
///   panel   the panel's own glass surface (and its lift) drawn as a plain fill
///   hidden  only the shown page is mounted (no page kept built behind it)
///   shell   shell furniture off: header, page top rows, island windows, bottom bar, composer, agent chat, notices
///   floor   the shown page is replaced by an empty view (a flat per-page fill)
/// `ATTIC_LADDER_COUNT=1` prints cumulative work counters beside the frame monitor's frames (`LDC ...`).
enum Ladder {
    static let cuts: Set<String> = Set((ProcessInfo.processInfo.environment["ATTIC_LADDER"] ?? "")
        .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    static let noBlur = cuts.contains("blur")
    static let noBars = cuts.contains("bars")
    static let noPanelGlass = cuts.contains("panel")
    static let onlyShown = cuts.contains("hidden")
    static let noShell = cuts.contains("shell")
    static let floor = cuts.contains("floor")
    /// page-boundary step 0 (scratch): after the warm visit, the shown Tasks tab host is moved out of its
    /// container to a plain AppKit sibling of the root host (`KeptContentHostingView.ladderMoveShownTabHost`).
    static let sibling = cuts.contains("sibling")
    /// page-boundary knockouts (scratch): A1 every hidden page slot disabled (`hdis`); A2 also every kept host's
    /// hidden root disabled and accessibility-hidden inside its own graph (`hout`); B no focus registration on the
    /// task row's controls (`rowfocus`); C the Tasks list's rows accessibility-hidden (`rowax`).
    static let hiddenDisabled = cuts.contains("hdis")
    static let hiddenOut = cuts.contains("hout")
    static let noRowFocus = cuts.contains("rowfocus")
    static let noRowAX = cuts.contains("rowax")
    /// page-detach round 2 (scratch): where a settled hidden page goes. No cut = R0 (it stays, the trunk);
    /// `det` out of the window (dfbdf620), `ps` parked in its own window, `pw` parked in a window never ordered in.
    static let parkForm: KeptPageParkForm = cuts.contains("det") ? .detach : cuts.contains("ps") ? .sameWindow
        : cuts.contains("pw") ? .parkingWindow : .none
    static let known: Set<String> = ["blur", "bars", "panel", "hidden", "shell", "floor", "sibling", "hdis", "hout", "rowfocus", "rowax",
                                     "det", "ps", "pw"]

    @MainActor static func start() {
        KeptContentDetachment.form = parkForm
        let unknown = cuts.subtracting(known).sorted()
        let line = "LADDER cuts=[\(cuts.sorted().joined(separator: ","))] blur=\(noBlur ? "off" : "on") bars=\(noBars ? "off" : "on")"
            + " panel=\(noPanelGlass ? "off" : "on") hidden=\(onlyShown ? "off" : "on") shell=\(noShell ? "off" : "on")"
            + " floor=\(floor ? "on" : "off") count=\(LadderCount.on ? 1 : 0) unknown=[\(unknown.joined(separator: ","))] park=\(KeptContentDetachment.form.rawValue)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
        LadderProbe.observe()
        LadderR3.install()
    }
}

/// Cumulative counters (main thread only), printed as `LDC <t> k=v ...` on a
/// frame when one changed. Keys starting with `m` are levels (mounted pages).
enum LadderCount {
    static let on = ProcessInfo.processInfo.environment["ATTIC_LADDER_COUNT"] == "1"
    enum Key: Int, CaseIterable {
        case shell, hostLayout, keptLayout, keptUpdate, sizeWrite
        case pTasks, pNotesLib, pNotesEd, pCal, pDraw, taskRow, noteRow
        case mTasks, mNotes, mCalendar, mCanvas
        // page-boundary step 0: root layout() microseconds and passes by ordinal within a frame or a size write;
        // kept layout() ran (us, count) or held; kept us nested inside a root layout(); kept needsUpdateConstraints sets;
        // root needsLayout=true sets by where they were made; the sibling move.
        case rootUs1, rootUs2, rootUs3, rootN1, rootN2, rootN3
        case keptRanUs, keptRan, keptHeld, keptNestedUs, keptUC
        case setC, setK, setR, setO, xMoved
        // page-detach round 2: page containers out of the root's tree now (a level), parks and returns.
        case mConcealed, conceal, restore
    }
    nonisolated(unsafe) static var ordinal = 0
    nonisolated(unsafe) static var inRoot = 0
    nonisolated(unsafe) static var inKept = 0
    nonisolated(unsafe) static var inConstraints = 0
    /// Times one root layout() and files it under its ordinal within the frame or size write.
    static func rootPass(_ body: () -> Void) {
        guard on else { return body() }
        ordinal += 1
        let n = min(ordinal, 3)
        inRoot += 1
        let t0 = CACurrentMediaTime()
        body()
        let us = Int((CACurrentMediaTime() - t0) * 1_000_000)
        inRoot -= 1
        add(n == 1 ? .rootUs1 : n == 2 ? .rootUs2 : .rootUs3, us)
        add(n == 1 ? .rootN1 : n == 2 ? .rootN2 : .rootN3)
    }
    /// Times one kept layout() that runs (not held).
    static func keptPass(_ body: () -> Void) {
        guard on else { return body() }
        inKept += 1
        let t0 = CACurrentMediaTime()
        body()
        let us = Int((CACurrentMediaTime() - t0) * 1_000_000)
        inKept -= 1
        add(.keptRanUs, us); add(.keptRan)
        if inRoot > 0 { add(.keptNestedUs, us) }
    }
    /// A root needsLayout = true: inside a kept host's needsUpdateConstraints setter (C), inside a kept
    /// layout() (K), inside the root's own layout() (R), or anywhere else (O: a run-loop block, an event, a timer).
    static func rootSet() {
        guard on else { return }
        add(inConstraints > 0 ? .setC : inKept > 0 ? .setK : inRoot > 0 ? .setR : .setO)
    }
    nonisolated(unsafe) static var c = [Int](repeating: 0, count: Key.allCases.count)
    nonisolated(unsafe) static var dirty = false
    @discardableResult @inline(__always)
    static func add(_ k: Key, _ n: Int = 1) -> Bool {
        guard on else { return true }
        if k == .sizeWrite { ordinal = 0 }
        c[k.rawValue] += n; dirty = true
        return true
    }
    static func mount(_ page: String, _ n: Int) {
        switch page {
        case "tasks": add(.mTasks, n)
        case "notes": add(.mNotes, n)
        case "calendar": add(.mCalendar, n)
        default: add(.mCanvas, n)
        }
    }
    static func flush(_ t: CFTimeInterval) {
        ordinal = 0
        guard on, dirty else { return }
        dirty = false
        var s = String(format: "LDC %.4f", t)
        for k in Key.allCases { s += " \(k)=\(c[k.rawValue])" }
        print(s)
    }
}

/// Layer-tree proof for the cuts: `LTREE <label> win=<class> vis=<bool> views=N layers=N blurviews=N backdrops=N glass=N`
/// (backdrops: layers whose class name holds "Backdrop"; glass: views or layers whose class name holds "Glass").
/// Printed 1.2 s after the first reveal, and on the distributed notification `<bundle id>.ladder.probe.<a|b|c>`.
enum LadderProbe {
    nonisolated(unsafe) static var revealsSeen = 0
    @MainActor static func observe() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for label in ["a", "b", "c"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(id).ladder.probe.\(label)"),
                                                                object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { walk(label) }
            }
        }
    }
    @MainActor static func revealed() {
        revealsSeen += 1
        guard revealsSeen == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { walk("reveal1") } }
    }
    /// The first four page changes (the rig's warm visit, before anything is timed): a walk 1.2 s after each, `sw1`...`sw4`.
    nonisolated(unsafe) static var sectionChanges = 0
    @MainActor static func sectionChanged() {
        sectionChanges += 1
        let n = sectionChanges
        guard n <= 4 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { walk("sw\(n)") } }
    }
    @MainActor static func walk(_ label: String) {
        if label == "a", Ladder.sibling {
            FileHandle.standardError.write(Data((KeptContentHostingView.ladderMoveShownTabHost() + "\n").utf8))
        }
        for w in NSApp.windows where w.isVisible {
            guard let root = w.contentView?.superview ?? w.contentView else { continue }
            var views = 0, blurViews = 0, glassViews = 0, pageHosts = 0, pageHostsHidden = 0, pageHostsParked = 0
            func visit(_ v: NSView) {
                views += 1
                if let c = v as? KeptContentContainer, let h = c.host, case .page? = PanelPageKeyboard.membership(of: h) {
                    pageHosts += 1
                    if c.isHidden { pageHostsHidden += 1 }
                    if c.superview is KeptPageParkingView { pageHostsParked += 1 }
                }
                let n = String(describing: type(of: v))
                if n.contains("AtticVariableBlurView") { blurViews += 1 }
                if n.contains("Glass") { glassViews += 1 }
                v.subviews.forEach(visit)
            }
            visit(root)
            var layers = 0, backdrops = 0, glassLayers = 0
            func walkLayer(_ l: CALayer) {
                layers += 1
                let n = String(describing: type(of: l))
                if n.contains("Backdrop") { backdrops += 1 }
                if n.contains("Glass") { glassLayers += 1 }
                (l.sublayers ?? []).forEach(walkLayer)
            }
            if let l = root.layer { walkLayer(l) }
            let line = "LTREE \(label) win=\(type(of: w)) views=\(views) layers=\(layers) blurviews=\(blurViews) backdrops=\(backdrops)"
                + " glassviews=\(glassViews) glasslayers=\(glassLayers) pagehosts=\(pageHosts) pagehostshidden=\(pageHostsHidden)"
                + " pagehostsparked=\(pageHostsParked) parkwin=\(KeptPageParkingWindow.parkedCount) " + LadderCount.Key.allCases.filter { "\($0)".hasPrefix("m") }
                .map { "\($0)=\(LadderCount.c[$0.rawValue])" }.joined(separator: " ")
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }
    }
}

/// R5's stand-in for the header's hidden ⌘1–⌘4 buttons (`PanelHeader`), so a
/// page switch is driven the same way on every rung. Nothing is drawn.
struct LadderPageKeys: View {
    let onSelectPage: (PanelPage) -> Void
    var body: some View {
        Group {
            ForEach(PanelPage.allCases) { target in
                Button(target.title) { onSelectPage(target) }
                    .keyboardShortcut(target.keyEquivalent, modifiers: .command)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// R7's floor page: an empty view with a flat fill per page, so a switch
/// still changes a pixel and its first frame can be timed.
struct LadderFloorPage: View {
    let page: PanelPage
    var body: some View {
        Color(white: page == .tasks ? 0.45 : page == .notes ? 0.55 : 0.5, opacity: 0.25)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// page-boundary knockouts (scratch): applies `apply` unless `cut` (a launch constant, so the branch never flips).
extension View {
    @ViewBuilder func ladderUnless<V: View>(_ cut: Bool, _ apply: (Self) -> V) -> some View {
        if cut { self } else { apply(self) }
    }
    @ViewBuilder func ladderIf<V: View>(_ cut: Bool, _ apply: (Self) -> V) -> some View {
        if cut { apply(self) } else { self }
    }
}

/// page-boundary knockout A2 (scratch): a kept host's hidden root, out of its own graph's focus and accessibility.
struct LadderHiddenHost: ViewModifier {
    let hide: Bool
    func body(content: Content) -> some View { content.disabled(hide).accessibilityHidden(hide) }
}


// MARK: - page-detach round 3 (scratch, never merged): item 1 (what a resize's mouse-down hit) and item 2 (the return)

@MainActor
enum LadderR3 {
    static var drags = 0
    static var resizeDrags = 0
    static func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    static func name(_ host: KeptContentHostingView) -> String {
        var v: NSView? = host
        while let c = v { if case .page(let p)? = PanelPageKeyboard.membership(of: c) { return "\(p)" }; v = c.superview }
        return "h\(UInt(bitPattern: ObjectIdentifier(host).hashValue) % 10_000)"
    }
    static func winLine(_ w: NSWindow?) -> String {
        guard let w else { return "none" }
        return "\(type(of: w))#\(w.windowNumber) vis=\(w.isVisible ? 1 : 0) key=\(w.isKeyWindow ? 1 : 0) main=\(w.isMainWindow ? 1 : 0)"
            + " occ=\(w.occlusionState.contains(.visible) ? 1 : 0) scale=\(w.backingScaleFactor) screen=\(w.screen.map { NSStringFromRect($0.frame) } ?? "nil")"
            + " ap=\(w.appearance?.name.rawValue ?? "nil")/\(w.effectiveAppearance.name.rawValue)"
    }
    static func parkLine() -> String {
        let w = NSApp.windows.first { $0.contentView is KeptPageParkingView }
        return w.map { "pw=[\(winLine($0)) frame=\(NSStringFromRect($0.frame)) parked=\($0.contentView?.subviews.count ?? 0)]" } ?? "pw=[none]"
    }
    static func install() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
            MainActor.assumeIsolated { see(e) }
            return e
        }
    }
    static func see(_ e: NSEvent) {
            switch e.type {
            case .leftMouseDown:
                drags = 0; resizeDrags = 0
                var hit = "none"
                if let cv = e.window?.contentView, let sv = cv.superview {
                    hit = cv.hitTest(sv.convert(e.locationInWindow, from: nil)).map { "\(type(of: $0))" } ?? "nil"
                }
                err(String(format: "LMD t=%.4f ev=%.4f loc=(%.1f,%.1f) win=[%@] hit=%@ keyWin=%@ wins=%d %@", CACurrentMediaTime(), e.timestamp,
                           NSEvent.mouseLocation.x, NSEvent.mouseLocation.y, winLine(e.window), hit,
                           NSApp.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "nil", NSApp.windows.count, parkLine()))
            case .leftMouseDragged: drags += 1
            case .leftMouseUp:
                err(String(format: "LMU t=%.4f drags=%d resizeDrags=%d win=%@ frame=%@", CACurrentMediaTime(), drags, resizeDrags,
                           e.window.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "nil", e.window.map { NSStringFromRect($0.frame) } ?? "-"))
            default: break
            }
    }
    static func drawn(_ host: KeptContentHostingView) {
        host.r3LogLayout = true
        err(String(format: "LDR t=%.4f host=%@ inWin=%@ bp=%d eap=%d", CACurrentMediaTime(), name(host),
                   host.window.map { "\(type(of: $0))" } ?? "nil", host.r3Backing, host.r3Appearance))
        host.r3Backing = 0; host.r3Appearance = 0
    }
    static func parked(_ host: KeptContentHostingView, us: Int, t: Double, from: NSWindow?) {
        err(String(format: "LPK t=%.4f us=%d host=%@ from=[%@] to=[%@] bp=%d eap=%d", t, us, name(host), winLine(from), winLine(host.window),
                   host.r3Backing, host.r3Appearance))
        host.r3Backing = 0; host.r3Appearance = 0
    }
    static func returned(_ host: KeptContentHostingView, us: Int, t: Double, from: NSWindow?) {
        err(String(format: "LRA t=%.4f us=%d host=%@ from=[%@] to=[%@] bp=%d eap=%d", t, us, name(host), winLine(from), winLine(host.window),
                   host.r3Backing, host.r3Appearance))
    }
}
