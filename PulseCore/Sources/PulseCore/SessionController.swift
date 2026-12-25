import Foundation

public enum CameraAccess: Equatable { case undetermined, allowed, denied }

public enum StopReason: String, Equatable {
    case timedOut = "timed_out"
    case interrupted = "interrupted"
    case overheated = "overheated"
    case cameraUnavailable = "camera_unavailable"
    case flashUnavailable = "flash_unavailable"
    case cameraError = "camera_error"
}

/// The physical camera and flash. Implemented by CameraService in the app and by a fake in tests.
public protocol PulseCamera: AnyObject {
    var access: CameraAccess { get }
    func requestAccess(_ completion: @escaping (Bool) -> Void)
    var availableLenses: [Lens] { get }
    /// `onFrame` runs on the camera queue. The other two run on the main queue.
    func start(lens: Lens,
               onFrame: @escaping (FrameSample) -> Void,
               onFlashOn: @escaping () -> Void,
               onFailure: @escaping (StopReason) -> Void)
    func switchLens(_ lens: Lens)
    func setLocked(_ locked: Bool)
    /// Turns off the flash and the camera. Safe to call at any time, more than once.
    func stop()
}

public protocol ScreenSleepControl: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

public enum SessionState: Equatable {
    case ready, requestingAccess, accessDenied, starting
    case active(EngineSnapshot)
    case result(PulseResult)
    case noResult(StopReason)
}

/// What one attempt produced. Written to the test log in DEBUG builds only.
public struct AttemptSummary: Equatable {
    public enum Outcome: String { case result, noResult = "no_result", cancelled }
    public var outcome: Outcome
    public var bpm: Int?
    public var validSeconds: Double
    public var elapsedSeconds: Double
    public var reason: String
}

/// Owns one measurement at a time. Use from the main thread.
public final class SessionController {
    public private(set) var state: SessionState = .ready { didSet { if state != oldValue { onChange?(state) } } }
    public private(set) var lastSnapshot = EngineSnapshot()
    public private(set) var currentLens: Lens = .wide
    public var onChange: ((SessionState) -> Void)?
    public var onAttemptFinished: ((AttemptSummary) -> Void)?
    /// Lenses in the order they are tried. The app sets this for the phone model.
    public var lensOrder: [Lens] = Lens.allCases
    /// Debug only: stay on one lens instead of looking for the covered one.
    public var fixedLens: Lens?

    private let camera: PulseCamera
    private let screen: ScreenSleepControl
    private let config: PulseConfig
    private let now: () -> Double
    private let deliver: (@escaping () -> Void) -> Void

    private var sessionID = 0
    private var running = false
    private var flashOnAt: Double?
    private var lensSince = 0.0
    private var savedIdleTimer = false
    private var locked = false

    /// - Parameters:
    ///   - now: monotonic seconds.
    ///   - deliver: moves work from the camera queue to the main queue.
    public init(camera: PulseCamera, screen: ScreenSleepControl, config: PulseConfig = PulseConfig(),
                now: @escaping () -> Double, deliver: @escaping (@escaping () -> Void) -> Void) {
        self.camera = camera; self.screen = screen; self.config = config
        self.now = now; self.deliver = deliver
    }

    /// True while the camera may be on.
    public var isRunning: Bool { running }

    // MARK: User actions

    public func start() {
        guard !running, state != .requestingAccess else { return }
        lastSnapshot = EngineSnapshot()
        switch camera.access {
        case .allowed: begin()
        case .denied: state = .accessDenied
        case .undetermined:
            sessionID += 1
            let id = sessionID
            state = .requestingAccess
            camera.requestAccess { [weak self] granted in
                guard let self, self.sessionID == id, self.state == .requestingAccess else { return }
                if granted { self.begin() } else { self.state = .accessDenied }
            }
        }
    }

    public func cancel() {
        if running { finish(.ready, .init(outcome: .cancelled, bpm: nil, validSeconds: lastSnapshot.cleanSeconds,
                                          elapsedSeconds: elapsed, reason: "cancelled")) }
        else { sessionID += 1; state = .ready }
    }

    /// Back from the permission message or a finished attempt.
    public func backToReady() { if !running { sessionID += 1; state = .ready } }

    /// Lock, background, call, camera error, overheating.
    public func stop(_ reason: StopReason) {
        guard running else {
            if state == .requestingAccess && reason == .interrupted { sessionID += 1; state = .ready }
            return
        }
        let detail = [reason.rawValue, lastSnapshot.lastRejection?.rawValue].compactMap { $0 }.joined(separator: "+")
        finish(.noResult(reason), .init(outcome: .noResult, bpm: nil, validSeconds: lastSnapshot.cleanSeconds,
                                        elapsedSeconds: elapsed, reason: reason == .timedOut ? detail : reason.rawValue))
    }

    /// Call several times per second while running. Enforces the flash limit even when no frames arrive.
    public func tick() {
        guard running else { return }
        if let on = flashOnAt, now() - on >= config.maxFlashSeconds { stop(.timedOut); return }
        lookForCoveredLens()
    }

    // MARK: Session

    private var elapsed: Double { flashOnAt.map { now() - $0 } ?? 0 }

    private func begin() {
        let lenses = usableLenses
        guard let lens = lenses.contains(currentLens) && preferCurrentLens ? currentLens : lenses.first else {
            state = .noResult(.cameraUnavailable)
            return
        }
        sessionID += 1
        let id = sessionID
        running = true
        flashOnAt = nil
        locked = false
        currentLens = lens
        lensSince = now()
        savedIdleTimer = screen.isIdleTimerDisabled
        screen.isIdleTimerDisabled = true
        state = .starting

        // One engine per session. Late frames of an old session only reach the old engine.
        let engine = MeasurementEngine(config: config)
        camera.start(lens: lens, onFrame: { [weak self, deliver] sample in
            let snapshot = engine.process(sample)
            deliver { self?.receive(snapshot, session: id) }
        }, onFlashOn: { [weak self] in
            guard let self, self.running, self.sessionID == id, self.flashOnAt == nil else { return }
            self.flashOnAt = self.now()
            self.lensSince = self.now()
        }, onFailure: { [weak self] reason in
            guard let self, self.sessionID == id else { return }
            self.stop(reason)
        })
    }

    private func receive(_ snapshot: EngineSnapshot, session: Int) {
        guard running, session == sessionID else { return }
        lastSnapshot = snapshot
        if case .finished(let result) = snapshot.phase {
            preferCurrentLens = true
            finish(.result(result), .init(outcome: .result, bpm: result.bpm, validSeconds: result.validSeconds,
                                          elapsedSeconds: elapsed, reason: ""))
            return
        }
        if snapshot.wantsCameraLock != locked {
            locked = snapshot.wantsCameraLock
            camera.setLocked(locked)
        }
        state = .active(snapshot)
    }

    /// The single clean-up path for result, cancel, timeout, interruption and error.
    private func finish(_ next: SessionState, _ summary: AttemptSummary) {
        running = false
        sessionID += 1
        camera.stop()
        screen.isIdleTimerDisabled = savedIdleTimer
        flashOnAt = nil
        state = next
        onAttemptFinished?(summary)
    }

    // MARK: Lens search

    /// After a success the same lens is tried first next time. Kept in memory only.
    private var preferCurrentLens = false

    private var usableLenses: [Lens] {
        let available = camera.availableLenses
        if let fixedLens { return available.filter { $0 == fixedLens } }
        return lensOrder.filter(available.contains)
    }

    /// Phones differ in which lens sits next to the flash, so look through each until one is covered.
    private func lookForCoveredLens() {
        guard flashOnAt != nil else { return }
        let waiting = lastSnapshot.phase == .waitingForFinger && lastSnapshot.contact != .contact
        guard waiting else { lensSince = now(); return }
        let lenses = usableLenses
        guard lenses.count > 1, now() - lensSince >= config.lensScanSeconds,
              let i = lenses.firstIndex(of: currentLens) else { return }
        currentLens = lenses[(i + 1) % lenses.count]
        lensSince = now()
        camera.switchLens(currentLens)
    }
}
