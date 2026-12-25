import Combine
import PulseCore
import UIKit

/// Connects the screen to the measurement. Used from the main thread only.
final class PulseViewModel: ObservableObject {
    @Published private(set) var state: SessionState = .ready
    let controller: SessionController
    private let camera: CameraService
    private var timer: Timer?
    private var thermalObserver: NSObjectProtocol?
    #if DEBUG
    let testLog = TestLogModel()
    #endif

    init(config: PulseConfig = PulseConfig()) {
        camera = CameraService(config: config)
        controller = SessionController(
            camera: camera, screen: ScreenSleep(), config: config,
            now: { ProcessInfo.processInfo.systemUptime },
            deliver: { work in DispatchQueue.main.async(execute: work) })
        controller.lensOrder = PhoneModel.lensOrder
        controller.onChange = { [weak self] state in self?.state = state }
        #if DEBUG
        controller.onAttemptFinished = { [weak self] summary in self?.testLog.record(summary) }
        #endif
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.checkTemperature()
            }
    }

    deinit {
        timer?.invalidate()
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
    }

    func measure() {
        controller.start()
        checkTemperature()
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.controller.tick()
            if !self.controller.isRunning && self.controller.state != .requestingAccess { timer.invalidate() }
        }
        // Common mode keeps the flash limit working while the user touches the screen.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() { controller.cancel() }
    func backToReady() { controller.backToReady() }

    /// Any loss of focus ends a running measurement: calls, lock, Control Center, app switch.
    func leftForeground(background: Bool) {
        if controller.isRunning || background { controller.stop(.interrupted) }
    }

    func returnedToForeground() {
        // Never restarts by itself. Only clears the permission message once access was given.
        if state == .accessDenied && camera.access != .denied { controller.backToReady() }
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func checkTemperature() {
        let heat = ProcessInfo.processInfo.thermalState
        if heat == .serious || heat == .critical { controller.stop(.overheated) }
    }
}

private final class ScreenSleep: ScreenSleepControl {
    var isIdleTimerDisabled: Bool {
        get { UIApplication.shared.isIdleTimerDisabled }
        set { UIApplication.shared.isIdleTimerDisabled = newValue }
    }
}

enum PhoneModel {
    /// Hardware name such as "iPhone14,3".
    static let identifier: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    /// The first lens to try. If no finger is seen, the others are tried in turn.
    /// iPhone 13 Pro and Pro Max have the main wide lens at the bottom, away from the flash.
    static var lensOrder: [Lens] {
        ["iPhone14,2", "iPhone14,3"].contains(identifier) ? [.telephoto, .wide, .ultraWide] : [.wide, .telephoto, .ultraWide]
    }
}
