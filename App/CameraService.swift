import AVFoundation
import PulseCore

/// Owns the rear camera and the flash. Frames are averaged in memory and released at once;
/// nothing is stored, logged or sent.
final class CameraService: NSObject, PulseCamera {
    private let config: PulseConfig
    /// Camera set-up and shutdown happen here, in order, away from the main thread.
    private let sessionQueue = DispatchQueue(label: "pulse.camera.session", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "pulse.camera.frames", qos: .userInitiated)

    // Used only on sessionQueue.
    private var session: AVCaptureSession?
    private var output: AVCaptureVideoDataOutput?
    private var device: AVCaptureDevice?
    private var receiver: FrameReceiver?
    private var observers: [NSObjectProtocol] = []
    private var torchObservation: NSKeyValueObservation?
    private var torchExpected = false
    private var generation = 0
    private var onFrame: ((FrameSample) -> Void)?
    private var onFailure: ((StopReason) -> Void)?

    init(config: PulseConfig) { self.config = config }

    // MARK: Access

    var access: CameraAccess {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .allowed
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    func requestAccess(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    // MARK: Lenses

    private static func find(_ lens: Lens) -> AVCaptureDevice? {
        let type: AVCaptureDevice.DeviceType
        switch lens {
        case .wide: type = .builtInWideAngleCamera
        case .telephoto: type = .builtInTelephotoCamera
        case .ultraWide: type = .builtInUltraWideCamera
        }
        guard let device = AVCaptureDevice.default(type, for: .video, position: .back), device.hasTorch else { return nil }
        return device
    }

    private(set) lazy var availableLenses: [Lens] = Lens.allCases.filter { CameraService.find($0) != nil }

    // MARK: Start

    func start(lens: Lens,
               onFrame: @escaping (FrameSample) -> Void,
               onFlashOn: @escaping () -> Void,
               onFailure: @escaping (StopReason) -> Void) {
        sessionQueue.async { [self] in
            tearDown()
            generation += 1
            let id = generation
            self.onFrame = onFrame
            self.onFailure = onFailure

            let session = AVCaptureSession()
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            self.session = session
            self.output = output
            observe(session)

            guard attach(lens, to: session, output: output, first: true) else { fail(.cameraUnavailable); return }
            session.startRunning()
            guard session.isRunning else { fail(.cameraError); return }
            guard turnTorchOn() else { fail(.flashUnavailable); return }
            DispatchQueue.main.async { onFlashOn() }

            // Last line of defence in case the app's own timer stops: the flash never outlives the limit.
            sessionQueue.asyncAfter(deadline: .now() + config.maxFlashSeconds + 1) { [weak self] in
                guard let self, self.generation == id, self.session != nil else { return }
                self.fail(.timedOut)
            }
        }
    }

    func switchLens(_ lens: Lens) {
        sessionQueue.async { [self] in
            guard let session, let output else { return }
            torchExpected = false
            guard attach(lens, to: session, output: output, first: false) else { fail(.cameraUnavailable); return }
            guard turnTorchOn() else { fail(.flashUnavailable); return }
        }
    }

    private func attach(_ lens: Lens, to session: AVCaptureSession, output: AVCaptureVideoDataOutput, first: Bool) -> Bool {
        guard let device = CameraService.find(lens), let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        for old in session.inputs { session.removeInput(old) }
        guard session.canAddInput(input) else { session.commitConfiguration(); return false }
        session.addInput(input)
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        if first {
            guard session.canAddOutput(output) else { session.commitConfiguration(); return false }
            session.addOutput(output)
        }
        guard let onFrame else { session.commitConfiguration(); return false }
        // A new receiver per lens, so every frame carries the lens it came from.
        let receiver = FrameReceiver(lens: lens, config: config, onFrame: onFrame)
        output.setSampleBufferDelegate(receiver, queue: frameQueue)
        self.receiver = receiver
        self.device = device
        session.commitConfiguration()
        prepare(device)
        return true
    }

    private func prepare(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        let fps = config.targetFPS
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= fps && fps <= $0.maxFrameRate }) {
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        }
        if device.activeFormat.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
        setAutomatic(device)
    }

    private func setAutomatic(_ device: AVCaptureDevice) {
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
    }

    func setLocked(_ locked: Bool) {
        sessionQueue.async { [self] in
            guard session != nil, let device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            guard locked else { setAutomatic(device); return }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
        }
    }

    // MARK: Flash

    private func turnTorchOn() -> Bool {
        guard let device, device.hasTorch, device.isTorchAvailable, (try? device.lockForConfiguration()) != nil else { return false }
        defer { device.unlockForConfiguration() }
        do { try device.setTorchModeOn(level: config.torchLevel) } catch { return false }
        torchExpected = true
        // iOS may switch the flash off by itself, for example when it gets warm.
        torchObservation = device.observe(\.isTorchActive, options: [.new]) { [weak self] observed, _ in
            guard let self else { return }
            self.sessionQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.torchExpected, self.device === observed, !observed.isTorchActive else { return }
                self.fail(.flashUnavailable)
            }
        }
        return true
    }

    // MARK: Stop

    func stop() {
        sessionQueue.async { [self] in tearDown() }
    }

    /// Flash first, then the camera. Runs for every ending and is safe to repeat.
    private func tearDown() {
        generation += 1
        torchExpected = false
        torchObservation = nil
        if let device, (try? device.lockForConfiguration()) != nil {
            if device.hasTorch { device.torchMode = .off }
            setAutomatic(device)
            device.unlockForConfiguration()
        }
        output?.setSampleBufferDelegate(nil, queue: nil)
        if let session, session.isRunning { session.stopRunning() }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        session = nil; output = nil; device = nil; receiver = nil; onFrame = nil; onFailure = nil
    }

    private func fail(_ reason: StopReason) {
        let report = onFailure
        tearDown()
        DispatchQueue.main.async { report?(reason) }
    }

    private func observe(_ session: AVCaptureSession) {
        let id = generation
        func watch(_ name: Notification.Name, _ reason: StopReason) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.fail(reason)
                }
            })
        }
        watch(AVCaptureSession.wasInterruptedNotification, .interrupted)
        watch(AVCaptureSession.runtimeErrorNotification, .cameraError)
    }
}

/// Reduces each frame to region averages on the frame queue.
private final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let lens: Lens
    private let analyzer: FrameAnalyzer
    private let onFrame: (FrameSample) -> Void

    init(lens: Lens, config: PulseConfig, onFrame: @escaping (FrameSample) -> Void) {
        self.lens = lens
        self.onFrame = onFrame
        analyzer = FrameAnalyzer(config: config)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard time.isFinite, CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        onFrame(analyzer.analyze(bgra: UnsafeRawPointer(base),
                                 width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels),
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), time: time, lens: lens))
    }
}
