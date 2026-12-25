import XCTest
@testable import PulseCore

private final class FakeCamera: PulseCamera {
    var access = CameraAccess.allowed
    var availableLenses: [Lens] = [.wide]
    var flashOn = false, cameraOn = false, stops = 0, starts = 0, locks: [Bool] = [], switches: [Lens] = []
    var onFrame: ((FrameSample) -> Void)?, onFlashOn: (() -> Void)?, onFailure: ((StopReason) -> Void)?
    var answer: ((Bool) -> Void)?
    func requestAccess(_ completion: @escaping (Bool) -> Void) { answer = completion }
    func start(lens: Lens, onFrame: @escaping (FrameSample) -> Void, onFlashOn: @escaping () -> Void, onFailure: @escaping (StopReason) -> Void) {
        starts += 1; cameraOn = true; flashOn = true
        self.onFrame = onFrame; self.onFlashOn = onFlashOn; self.onFailure = onFailure
    }
    func switchLens(_ lens: Lens) { switches.append(lens) }
    func setLocked(_ locked: Bool) { locks.append(locked) }
    func stop() { stops += 1; cameraOn = false; flashOn = false }
}
private final class FakeScreen: ScreenSleepControl { var isIdleTimerDisabled = false }

final class SessionTests: XCTestCase {
    private var camera = FakeCamera(), screen = FakeScreen(), clock = 0.0
    private var summaries: [AttemptSummary] = []
    private var controller: SessionController!

    override func setUp() {
        camera = FakeCamera(); screen = FakeScreen(); clock = 0; summaries = []
        controller = SessionController(camera: camera, screen: screen, now: { [unowned self] in clock }, deliver: { $0() })
        controller.onAttemptFinished = { [unowned self] in summaries.append($0) }
    }

    private func startMeasuring() { controller.start(); camera.onFlashOn?() }
    private func feed(_ samples: [FrameSample]) {
        for s in samples { clock = s.time; camera.onFrame?(s); controller.tick() }
    }
    private func assertCleanedUp(_ line: UInt = #line) {
        XCTAssertFalse(camera.flashOn, line: line); XCTAssertFalse(camera.cameraOn, line: line)
        XCTAssertFalse(screen.isIdleTimerDisabled, line: line); XCTAssertFalse(controller.isRunning, line: line)
    }

    func testSuccessfulSessionCleansUpAndReports() {
        startMeasuring()
        XCTAssertTrue(screen.isIdleTimerDisabled)
        feed(SyntheticPulse(bpm: 72, noise: 0.0003).samples(seconds: 40, startAt: 0.1))
        guard case .result(let r) = controller.state else { return XCTFail("\(controller.state)") }
        XCTAssertEqual(Double(r.bpm), 72, accuracy: 2)
        assertCleanedUp()
        XCTAssertEqual(camera.locks, [true])
        XCTAssertEqual(summaries.map(\.outcome), [.result])
        XCTAssertEqual(summaries.first?.bpm, r.bpm)
    }

    func testCancelInEveryActiveState() {
        controller.start(); controller.cancel()
        XCTAssertEqual(controller.state, .ready); assertCleanedUp()
        for seconds in [0.1, 1.0, 12.0] {
            startMeasuring()
            let t0 = clock
            feed(SyntheticPulse(bpm: 72).samples(seconds: seconds, startAt: t0 + 0.05))
            controller.cancel()
            XCTAssertEqual(controller.state, .ready); assertCleanedUp()
        }
        XCTAssertEqual(summaries.map(\.outcome), Array(repeating: .cancelled, count: 4))
    }

    func testEveryStopReasonCleansUp() {
        for reason in [StopReason.interrupted, .overheated, .cameraError, .flashUnavailable, .cameraUnavailable] {
            startMeasuring()
            controller.stop(reason)
            XCTAssertEqual(controller.state, .noResult(reason)); assertCleanedUp()
            startMeasuring()
            camera.onFailure?(reason)
            XCTAssertEqual(controller.state, .noResult(reason)); assertCleanedUp()
        }
        XCTAssertTrue(summaries.allSatisfy { $0.bpm == nil && $0.outcome == .noResult })
    }

    func testFlashLimitWithoutAnyFrames() {
        startMeasuring()
        clock = 44.9; controller.tick(); XCTAssertTrue(controller.isRunning)
        clock = 45; controller.tick()
        XCTAssertEqual(controller.state, .noResult(.timedOut)); assertCleanedUp()
    }

    func testFlashLimitIncludesWaitingAndRetries() {
        startMeasuring()
        let room = (0..<600).map { SyntheticPulse.frame(Double($0) / 30, red: 120, green: 115, blue: 105) }
        feed(room)
        feed(SyntheticPulse(bpm: 72).samples(seconds: 40, startAt: 20))
        XCTAssertEqual(controller.state, .noResult(.timedOut), "20 s waiting leaves no room for 30 s")
        assertCleanedUp()
        XCTAssertEqual(summaries.last!.elapsedSeconds, 45, accuracy: 0.1)
        XCTAssertNil(summaries.last?.bpm)
    }

    func testLateFramesOfOldSessionAreIgnored() {
        startMeasuring()
        let oldFrames = camera.onFrame!, oldFailure = camera.onFailure!, oldFlash = camera.onFlashOn!
        feed(SyntheticPulse(bpm: 150).samples(seconds: 29, startAt: 0.1))
        controller.cancel()
        startMeasuring()
        let before = controller.state
        for s in SyntheticPulse(bpm: 150).samples(seconds: 40, startAt: 0.1) where s.time > 29 { oldFrames(s) }
        oldFailure(.cameraError); clock += 5; oldFlash()
        XCTAssertEqual(controller.state, before)
        XCTAssertTrue(controller.isRunning)
        clock = 100; controller.cancel()
        for s in SyntheticPulse(bpm: 150).samples(seconds: 40, startAt: 200) { oldFrames(s) }
        XCTAssertEqual(controller.state, .ready)
    }

    func testNewAttemptClearsOldResult() {
        startMeasuring()
        feed(SyntheticPulse(bpm: 72).samples(seconds: 40, startAt: 0.1))
        guard case .result = controller.state else { return XCTFail() }
        controller.start()
        XCTAssertEqual(controller.state, .starting)
        XCTAssertNil(controller.lastSnapshot.liveBPM); XCTAssertEqual(controller.lastSnapshot.cleanSeconds, 0)
    }

    func testStoppedSessionDoesNotRestartByItself() {
        startMeasuring()
        controller.stop(.interrupted)
        clock = 10; controller.tick(); controller.stop(.interrupted)
        XCTAssertEqual(camera.starts, 1); XCTAssertEqual(summaries.count, 1)
    }

    func testScreenSleepSettingIsRestoredNotOverwritten() {
        screen.isIdleTimerDisabled = true
        startMeasuring(); controller.cancel()
        XCTAssertTrue(screen.isIdleTimerDisabled)
    }

    func testPermissionFlow() {
        camera.access = .undetermined
        controller.start()
        XCTAssertEqual(controller.state, .requestingAccess); XCTAssertEqual(camera.starts, 0)
        camera.answer?(false)
        XCTAssertEqual(controller.state, .accessDenied); XCTAssertEqual(camera.starts, 0)
        controller.backToReady(); XCTAssertEqual(controller.state, .ready)
        camera.access = .denied; controller.start(); XCTAssertEqual(controller.state, .accessDenied)
        camera.access = .undetermined; controller.backToReady(); controller.start()
        let answer = camera.answer
        controller.stop(.interrupted); answer?(true)
        XCTAssertEqual(controller.state, .ready, "leaving the app during the question must not start the flash")
        XCTAssertEqual(camera.starts, 0)
    }

    func testLooksForTheCoveredLens() {
        camera.availableLenses = [.wide, .telephoto, .ultraWide]
        controller.lensOrder = [.telephoto, .wide, .ultraWide]
        startMeasuring()
        XCTAssertEqual(controller.currentLens, .telephoto)
        func room(_ from: Double, _ to: Double, _ lens: Lens) -> [FrameSample] {
            (Int(from * 30)..<Int(to * 30)).map { SyntheticPulse.frame(Double($0) / 30, red: 120, green: 115, blue: 105, lens: lens) }
        }
        feed(room(0, 4.2, .telephoto))
        XCTAssertEqual(camera.switches, [.wide])
        feed(SyntheticPulse(bpm: 68).samples(seconds: 40, startAt: 5))
        XCTAssertEqual(camera.switches, [.wide], "no more searching once a finger is found")
        guard case .result = controller.state else { return XCTFail("\(controller.state)") }
        controller.start()
        XCTAssertEqual(controller.currentLens, .wide, "the working lens is tried first next time")
        controller.cancel(); controller.fixedLens = .ultraWide; startMeasuring()
        XCTAssertEqual(controller.currentLens, .ultraWide)
        clock += 10; controller.tick(); XCTAssertEqual(camera.switches.count, 1)
    }

    func testChangingLensResetsMeasurement() {
        let engine = MeasurementEngine()
        for s in SyntheticPulse(bpm: 72).samples(seconds: 12, startAt: 0) { _ = engine.process(s) }
        let snap = engine.process(SyntheticPulse.frame(12.1, red: 190, green: 36, blue: 14, lens: .telephoto))
        XCTAssertEqual(snap.phase, .waitingForFinger); XCTAssertEqual(snap.cleanSeconds, 0)
    }
}

final class TestLogTests: XCTestCase {
    private func row(_ attempt: Int) -> TestLogRow {
        var r = TestLogRow()
        r.sessionID = "S-ABCD"; r.attempt = attempt; r.participant = "P-7K3F"; r.outcome = "result"; r.appBPM = 72
        return r
    }

    func testHeaderAndFieldCountMatch() {
        XCTAssertEqual(TestLog.header.split(separator: ",").count, 15)
        XCTAssertEqual(row(1).line.split(separator: ",", omittingEmptySubsequences: false).count, 15)
    }
    func testReferenceFillsErrorAndReplacesOnlyThatAttempt() {
        var log = TestLog(); log.upsert(row(1)); log.upsert(row(2)); log.upsert(row(12))
        var r = row(1); r.referenceBPM = 75; log.upsert(r)
        XCTAssertEqual(log.count, 3)
        XCTAssertTrue(log.lines[0].contains(",75,72,3,"))
        XCTAssertEqual(TestLog(text: log.text), log, "reading the file back keeps every line")
    }
    func testNoResultLeavesNumbersBlank() {
        var r = row(1); r.appBPM = nil; r.referenceBPM = 70; r.outcome = "no_result"; r.rejection = "timed_out"
        XCTAssertTrue(r.line.contains(",70,,,"))
    }
    func testCommasInTextAreQuoted() {
        var r = row(1); r.referenceDevice = "Polar \"H10\", chest"
        XCTAssertTrue(r.line.contains("\"Polar \"\"H10\"\", chest\""))
    }
}
