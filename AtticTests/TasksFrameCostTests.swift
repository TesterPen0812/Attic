import AppKit
import QuartzCore
import SwiftData
import SwiftUI
import XCTest
@testable import Attic

// BEGIN COST BUDGET POLICY
/// OD-6: reference hosts collect identical timings without absolute gates.
/// Only the baseline commands set TEST_RUNNER_ATTIC_COST_REFERENCE_ONLY=1;
/// xcodebuild forwards it to the test host as ATTIC_COST_REFERENCE_ONLY.
enum CostBudget {
    static var referenceOnly: Bool {
        ProcessInfo.processInfo.environment["ATTIC_COST_REFERENCE_ONLY"] == "1"
    }

    static func assertLessThanOrEqual(_ measured: Double, _ bound: Double, _ message: String = "",
                                     file: StaticString = #filePath, line: UInt = #line) {
        if referenceOnly {
            print("ATTIC_COST_REFERENCE measured_ms=\(measured) bound_ms=\(bound) assertion=disabled \(message)")
            return
        }
        XCTAssertLessThanOrEqual(measured, bound, message, file: file, line: line)
    }

    static func assertLessThan(_ measured: Double, _ bound: Double, _ message: String = "",
                               file: StaticString = #filePath, line: UInt = #line) {
        if referenceOnly {
            print("ATTIC_COST_REFERENCE measured_ms=\(measured) bound_ms=\(bound) assertion=disabled \(message)")
            return
        }
        XCTAssertLessThan(measured, bound, message, file: file, line: line)
    }
}
// END COST BUDGET POLICY

/// Round 11 (performance): what each interaction costs the main thread,
/// headless, on the spec's seeded sizes (500 open tasks, 500 in Later,
/// 5,000 in the Done log, with dates, tags and priorities mixed in). Each
/// "frame" is the change, then the run loop turn, layout, display and the
/// Core Animation commit that put it on screen, timed together. It prints
/// what it measures (`ATTIC_FRAME_COST`) and sets no budget of its own: a
/// 120 Hz frame is 8.3 ms, the spec's page switch budget is 50 ms, and the
/// judgement is made on an optimized build (`Scripts/run_optimized_tests.zsh`)
/// and the owner's Mac, not here. Only coarse sanity bounds are asserted,
/// far above any budget, so a slow CI runner never fails it.
@MainActor
final class TasksFrameCostTests: XCTestCase {
    private var hosted: FrameCostHost?

    override func tearDown() async throws {
        hosted?.close()
        hosted = nil
        try await super.tearDown()
    }

    /// Comparable input-to-frame candidates, with the actual Tasks page
    /// hosted off-screen and the same interactions at both list sizes.
    /// A frame includes the action, run-loop turn, layout, display and
    /// Core Animation flush; it is not an on-screen pixel latency claim.
    func testH12TickReorderAndRowTypingInputToFrameCandidates() throws {
        guard ProcessInfo.processInfo.environment["ATTIC_KEY_WINDOW_TESTS"] == "1" else {
            throw XCTSkip("Hosted keyboard timing requires ATTIC_KEY_WINDOW_TESTS=1")
        }
        for taskCount in [20, 500] {
            let host = try FrameCostHost(taskCount: taskCount)
            hosted = host
            let ids = host.model.rows(for: .now).map(\.id)
            XCTAssertEqual(ids.count, taskCount)
            let tickID = ids[2], reorderID = ids[4], titleID = ids[7]

            var ticks: [Double] = []
            for _ in 0..<10 {
                var success = false
                let sample = host.frame { success = host.model.toggleDone(tickID).isApplied }
                XCTAssertTrue(success)
                ticks.append(sample)
                host.model.releaseHold(tickID)
                host.spin(0.04)
            }

            var reorders: [Double] = []
            for index in 0..<10 {
                let before = host.model.rows(for: .now).map(\.id)
                var success = false
                let sample = host.frame {
                    success = host.model.moveBy(reorderID, offset: index.isMultiple(of: 2) ? 1 : -1).isApplied
                }
                XCTAssertTrue(success)
                XCTAssertNotEqual(before, host.model.rows(for: .now).map(\.id), "reorder must actually change what is shown")
                reorders.append(sample)
                host.spin(0.04)
            }

            host.model.selectOnly(titleID)
            host.model.beginEditingTitle(titleID)
            host.spin(0.4)
            let editBefore = host.model.editingTitle
            let typed = host.type(" input to frame candidate", focusAddBar: false, settle: false)
            XCTAssertEqual(host.model.editingTitle, editBefore + " input to frame candidate",
                           "the measured keystrokes must reach the row editor")
            print("ATTIC_H12_INPUT_FRAME tasks=\(taskCount) tick=\(Self.stats(ticks)) reorder=\(Self.stats(reorders)) row_typing=\(Self.stats(typed))")
            host.model.cancelEditing()
            host.close()
            hosted = nil
        }
    }

    func testMeasuresWhatEachInteractionCostsTheMainThread() throws {
        guard ProcessInfo.processInfo.environment["ATTIC_KEY_WINDOW_TESTS"] == "1" else {
            throw XCTSkip("Requires ATTIC_KEY_WINDOW_TESTS=1 and an exclusive desktop")
        }
        let host = try FrameCostHost()
        hosted = host
        // Measure the chosen default, Lively.
        let feel = MotionFeelUnderTest.apply()
        defer { MotionFeelUnderTest.restore() }
        var report: [String] = ["feel=\(feel)"]
        // Profiling seam: one scenario, repeated (ATTIC_FRAME_COST_LOOP).
        if let loop = ProcessInfo.processInfo.environment["ATTIC_FRAME_COST_LOOP"] {
            let ids = host.model.rows(for: .now).prefix(6).map(\.id)
            let until = Date().addingTimeInterval(20)
            while Date() < until {
                switch loop {
                case "select": for id in ids { _ = host.frame { host.model.selectOnly(id) } }
                case "click": for tab in [TasksTab.backlog, .now] { _ = host.click(tab) }
                default: _ = host.swipe(from: .now, steps: 40, dx: -9); host.place(.now)
                }
            }
            return
        }

        // A tab click, as `AtticPageTabs` makes it, to each page and back;
        // the first frame (the model's change, the page's build, the
        // slide's first step) and the whole slide's frames.
        var clickFirst: [TasksTab: [Double]] = [:]
        var clickFrames: [Double] = []
        for _ in 0..<3 {
            for tab in [TasksTab.backlog, .done, .now] {
                let result = host.click(tab)
                clickFirst[tab, default: []].append(result.first)
                clickFrames += result.frames
            }
        }
        report.append("click-first " + Self.byTab(clickFirst))
        report.append("click-slide-frames " + Self.stats(clickFrames))
        // Where a click's first frame goes (to Later, cold or not).
        let phases = host.framePhases {
            withAnimation(AtticMotionPreset.slide.animation(reduceMotion: false)) { host.model.select(tab: .backlog) }
        }
        report.append("click-first-parts " + phases.map { String(format: "%.1f", $0) }.joined(separator: "/"))
        host.place(.now)

        // The same clicks with every page already built (what keeping the
        // pages built would give), and what a selection change costs with
        // one page built and with three.
        var warmFirst: [TasksTab: [Double]] = [:]
        var selectOne: [Double] = []
        var selectThree: [Double] = []
        let ids = host.model.rows(for: .now).prefix(6).map(\.id)
        for _ in 0..<3 {
            for _ in 0..<3 { for id in ids { selectOne.append(host.frame { host.model.selectOnly(id) }) } }
            for tab in [TasksTab.backlog, .done, .now] {
                _ = host.frame { host.model.pagerSwipe.span.pages = 0...2 }
                host.spin(0.1)
                if tab == .now { for id in ids { selectThree.append(host.frame { host.model.selectOnly(id) }) } }
                warmFirst[tab, default: []].append(host.frame {
                    withAnimation(AtticMotionPreset.slide.animation(reduceMotion: false)) { host.model.select(tab: tab) }
                })
                host.spin(0.8)
            }
        }
        report.append("warm-click-first " + Self.byTab(warmFirst))
        report.append("select-1-page " + Self.stats(selectOne))
        report.append("select-3-pages " + Self.stats(selectThree))

        // A swipe from Now to Later: the first sideways movement (it
        // draws Later), the frames that follow the fingers, then the
        // release's settle.
        var swipeFirst: [Double] = []
        var swipeFrames: [Double] = []
        var settleFrames: [Double] = []
        for _ in 0..<3 {
            let result = host.swipe(from: .now, steps: 40, dx: -9)
            swipeFirst.append(result.first)
            swipeFrames += result.follow
            settleFrames += result.settle
            host.place(.now)
        }
        report.append("swipe-first " + Self.stats(swipeFirst))
        report.append("swipe-follow-frames " + Self.stats(swipeFrames))
        report.append("swipe-settle-frames " + Self.stats(settleFrames))

        // Typing in the add bar on Now (500 rows behind it).
        host.place(.now)
        let keys = host.type("Call the plumber tomorrow #home")
        report.append("keystroke " + Self.stats(keys) + " typed=\(host.model.addBar.text.count)")

        // Typing in a row's title editor, then in Done's search.
        host.place(.now)
        if let id = host.model.rows(for: .now).dropFirst(2).first?.id {
            host.model.selectOnly(id)
            host.model.beginEditingTitle(id)
            host.spin(0.5)
            let frames = host.type(" and more", focusAddBar: false)
            report.append("title-keystroke " + Self.stats(frames) + " typed=\(host.model.titleEdit.text.count)")
            host.model.cancelEditing()
            host.spin(0.3)
        }
        host.place(.done)
        host.model.beginSearch()
        host.spin(0.6)
        // No settling wait after the last key: the 75 ms idle publication
        // must still be pending, so the frame timed next is the one that
        // publishes the query and shows its results (GPT-6.1's PR prep
        // review, P2: the wait used to publish them unmeasured).
        let searchFrames = host.type("task 12", focusAddBar: false, settle: false)
        // The keystroke frames no longer publish the query (it waits for
        // 75 ms idle): the frame the results arrive in is its own entry.
        // `pending=no` means the results already arrived inside one of the
        // keystroke frames above (and count in their maximum).
        let pending = host.model.doneSearch != host.model.doneSearchInput.text
        XCTAssertTrue(pending, "the results frame must publish the query, not repeat a published one")
        let resultsFrame = host.frame { host.model.flushDoneSearchInput() }
        XCTAssertEqual(host.model.doneSearch, "task 12")
        host.spin(0.3)
        report.append("search-keystroke " + Self.stats(searchFrames) + " typed=\(host.model.doneSearch.count)")
        report.append(String(format: "search-results %.1fms pending=%@", resultsFrame, pending ? "yes" : "no"))
        host.model.doneSearch = ""
        host.place(.now)

        print("ATTIC_FRAME_COST " + report.joined(separator: " | "))
        print("ATTIC_FRAME_KEYS text=Call the plumber tomorrow #home raw_ms=\(keys)")
        // Sanity only (see the type's comment).
        CostBudget.assertLessThan(Self.median(keys), 500)
        XCTAssertEqual(host.model.tab, .now)
    }

    // MARK: Reporting

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    static func stats(_ values: [Double]) -> String {
        String(format: "n=%d median=%.1fms p90=%.1fms max=%.1fms over8.3=%d", values.count, median(values),
               percentile(values, 0.9), values.max() ?? 0, values.filter { $0 > 1000.0 / 120 }.count)
    }

    static func byTab(_ samples: [TasksTab: [Double]]) -> String {
        [TasksTab.now, .backlog, .done].map { tab in
            "\(tab.identifier)=" + String(format: "%.1fms", median(samples[tab] ?? []))
        }.joined(separator: " ")
    }
}

/// The Tasks page on the spec's seeded sizes, in a window off screen, as
/// the panel hosts it; each step is timed as one frame.
@MainActor
private final class InputCostHostingView<Content: View>: NSHostingView<Content> {
    private(set) var layoutPasses = 0
    override func layout() {
        layoutPasses += 1
        super.layout()
    }
}

@MainActor
final class FrameCostHost {
    let store: TaskStore
    let model: TasksPageModel
    let window: NSPanel
    let focus = Hosted.Focus()
    private var time: TimeInterval = 1_000
    private var layoutPassCount: () -> Int = { 0 }
    var layoutPasses: Int { layoutPassCount() }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    init(taskCount: Int? = nil) throws {
        let container = try PersistenceController.makeContainer(inMemory: true, cloudSyncEnabled: false)
        if let taskCount {
            let context = ModelContext(container)
            for index in 0..<taskCount {
                let task = TaskItem(title: "H12 row \(index)", manualOrder: Int64(index) * 1_024)
                task.listOrderVersion = TaskItem.currentListOrderVersion
                context.insert(task)
            }
            try context.save()
        } else if ProcessInfo.processInfo.environment["ATTIC_EXP_SEED"] == "demo" {
            try TasksPagePreview.seedDemo(in: container)
        } else {
            try TasksPagePreview.seedScale(in: container)
        }
        store = TaskStore(container: container)
        model = TasksPageModel(library: AtticLibrary(tasks: store), services: TasksPageServices())
        // Comparison seam: ATTIC_FRAME_COST_WARM=0 keeps no page built beside the one shown.
        model.pagerSwipe.motion.warms = ProcessInfo.processInfo.environment["ATTIC_FRAME_COST_WARM"] != "0"
        let size = CGSize(width: AtticLayout.panelSize.width, height: 560)
        let focus = focus
        let page = TasksPage(model: model, store: store, layout: PanelPageLayout(cornerSize: 52, panelSize: size),
                             addBarFocused: Binding(get: { focus.addBar }, set: { focus.addBar = $0 }))
        window = Panel(contentRect: CGRect(origin: CGPoint(x: -4_000, y: -4_000), size: size),
                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = InputCostHostingView(rootView: page.atticDesign(AtticDesignContext(mode: .light))
            .frame(width: size.width, height: size.height))
        window.contentView = host
        layoutPassCount = { [weak host] in host?.layoutPasses ?? 0 }
        window.orderFront(nil)
        window.makeKey()
        spin(1)
    }

    func close() { window.close() }

    func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// One frame: the change, a run loop turn, layout, display and the
    /// commit, in milliseconds.
    func frame(_ change: () -> Void = {}) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        change()
        RunLoop.current.run(until: Date())
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    /// One frame split into its parts (change, run loop, layout, display,
    /// commit), in milliseconds.
    func framePhases(_ change: () -> Void) -> [Double] {
        var marks = [DispatchTime.now().uptimeNanoseconds]
        change()
        marks.append(DispatchTime.now().uptimeNanoseconds)
        RunLoop.current.run(until: Date())
        marks.append(DispatchTime.now().uptimeNanoseconds)
        window.contentView?.layoutSubtreeIfNeeded()
        marks.append(DispatchTime.now().uptimeNanoseconds)
        window.displayIfNeeded()
        marks.append(DispatchTime.now().uptimeNanoseconds)
        CATransaction.flush()
        marks.append(DispatchTime.now().uptimeNanoseconds)
        return zip(marks.dropFirst(), marks).map { Double($0 - $1) / 1_000_000 }
    }

    /// The pager's position changes over its settle, one frame each,
    /// until it rests (at most two seconds).
    private func settleFrames() -> [Double] {
        var frames: [Double] = []
        let motion = model.pagerSwipe.motion
        let deadline = Date().addingTimeInterval(2)
        var last = motion.position
        while motion.isSettling, Date() < deadline {
            // Wait for the driver's next step, then time the frame it asks for.
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(1.0 / 240))
            guard motion.position != last else { continue }
            last = motion.position
            frames.append(frame())
        }
        return frames
    }

    /// Places the page on `tab` at once and lets it rest.
    func place(_ tab: TasksTab) {
        model.select(tab: tab)
        model.showPagerPage(animated: false)
        spin(0.6)
    }

    /// A tab click (as the tabs make it): its first frame, then the frames
    /// of its slide.
    func click(_ tab: TasksTab) -> (first: Double, frames: [Double]) {
        let first = frame {
            withAnimation(AtticMotionPreset.slide.animation(reduceMotion: false)) { model.select(tab: tab) }
        }
        let frames = settleFrames()
        spin(0.6)
        return (first, frames)
    }

    /// A swipe of `steps` sideways movements of `dx` from `tab`, released.
    func swipe(from tab: TasksTab, steps: Int, dx: CGFloat) -> (first: Double, follow: [Double], settle: [Double]) {
        func send(_ phase: TasksPagerSwipe.Sample.Phase, dx: CGFloat = 0) {
            time += 1.0 / 120
            _ = model.pagerScrolled(.init(phase: phase, dx: dx, time: time), allowed: true)
        }
        _ = frame { send(.began) }
        let first = frame { send(.changed, dx: dx) }
        var follow: [Double] = []
        for _ in 1..<steps { follow.append(frame { send(.changed, dx: dx) }) }
        var settle = [frame { send(.ended) }]
        settle += settleFrames()
        spin(0.6)
        return (first, follow, settle)
    }

    /// Types `text` into the add bar, one key a frame.
    /// `settle` false returns at once after the last key, before any idle
    /// work (Done's 75 ms query publication) can run.
    func type(_ text: String, focusAddBar: Bool = true, settle: Bool = true) -> [Double] {
        if focusAddBar {
            focus.addBar = true
            // The binding is not observed: the page reads it on its next redraw.
            model.objectWillChange.send()
            spin(0.3)
        }
        var frames: [Double] = []
        for character in text {
            let characters = String(character)
            frames.append(frame {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: 0)!
                    NSApp.postEvent(event, atStart: false)
                }
                Hosted.pumpEvents()
            })
        }
        if settle { spin(0.3) }
        return frames
    }
}

/// Scratch only (PR 98 swipe-follow round): where the main thread spends a follow frame, sampled
/// by /usr/bin/sample while a Now-to-Later swipe follows the fingers, the same on trunk and head.
@MainActor
final class SwipeFollowSampleProbeTests: XCTestCase {
    func testSwipeFollowSample() throws {
        guard ProcessInfo.processInfo.environment["ATTIC_KEY_WINDOW_TESTS"] == "1" else {
            throw XCTSkip("Hosted timing requires ATTIC_KEY_WINDOW_TESTS=1")
        }
        let host = try FrameCostHost()
        defer { host.close() }
        host.place(.now)
        _ = host.swipe(from: .now, steps: 40, dx: -9)
        host.place(.now)
        var time: TimeInterval = 1_000_000
        func send(_ phase: TasksPagerSwipe.Sample.Phase, dx: CGFloat = 0) {
            time += 1.0 / 120
            _ = host.model.pagerScrolled(.init(phase: phase, dx: dx, time: time), allowed: true)
        }
        _ = host.frame { send(.began) }
        let out = NSTemporaryDirectory() + "pr98-sample-\(UUID().uuidString).txt"
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(getpid())", "3", "1", "-mayDie", "-file", out]
        let pipe = Pipe()
        sampler.standardOutput = pipe
        sampler.standardError = pipe
        final class Flag: @unchecked Sendable { var on = false; let lock = NSLock()
            func set() { lock.lock(); on = true; lock.unlock() }
            var value: Bool { lock.lock(); defer { lock.unlock() }; return on } }
        let sampling = Flag()
        let reader = pipe.fileHandleForReading
        Thread.detachNewThread {
            var seen = ""
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                seen += String(decoding: data, as: UTF8.self)
                if seen.contains("Sampling process") { sampling.set() }
            }
        }
        try sampler.run()
        let ready = Date()
        // The sampler loads symbols first: follow frames start once it says it is sampling.
        while !sampling.value, sampler.isRunning, Date().timeIntervalSince(ready) < 240 { host.spin(0.05) }
        print("PR98_SAMPLE_READY after_s=\(Date().timeIntervalSince(ready)) sampling=\(sampling.value)")
        let start = Date()
        var dx: CGFloat = -9
        var frames: [Double] = []
        while sampler.isRunning, Date().timeIntervalSince(start) < 30 {
            frames.append(host.frame { send(.changed, dx: dx) })
            if frames.count % 40 == 0 { dx = -dx }
        }
        sampler.waitUntilExit()
        _ = host.frame { send(.ended) }
        host.spin(0.8)
        let sorted = frames.sorted()
        print("PR98_SAMPLE frames=\(frames.count) median_ms=\(sorted[sorted.count / 2]) exit=\(sampler.terminationStatus)")
        let text = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
        var inMain = false
        var mainTotal = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("    ") && trimmed.first?.isNumber == true && trimmed.contains("Thread_") {
                inMain = trimmed.contains("DispatchQueue_1") || trimmed.contains("main-thread") || trimmed.contains("com.apple.main-thread")
                if inMain { mainTotal = Int(trimmed.split(separator: " ").first ?? "") ?? 0; print("PR98_SAMPLE_MAIN " + trimmed.prefix(160)) }
                continue
            }
            guard inMain, mainTotal > 0 else { continue }
            let digits = trimmed.drop { !$0.isNumber }
            guard let count = Int(digits.prefix { $0.isNumber }), count * 40 >= mainTotal else { continue }
            let depth = line.prefix { $0 == " " || $0 == "+" || $0 == "!" || $0 == ":" || $0 == "|" }.count
            print("PR98_SAMPLE_G d=\(depth) " + String(digits.prefix(200)))
        }
        if let range = text.range(of: "Sort by top of stack") {
            for line in text[range.lowerBound...].split(separator: "\n").prefix(45) { print("PR98_SAMPLE_TOP " + line.prefix(170)) }
        }
    }
}
