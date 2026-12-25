import PulseCore
import SwiftUI

struct PulseView: View {
    @ObservedObject var model: PulseViewModel
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var showsDetails = true
    @State private var showsLog = false
    #endif

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.top, Theme.bottom], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 0) {
                debugBar
                guidance
                Spacer(minLength: 8)
                PulseDial(number: number, caption: caption, progress: progress)
                    .frame(maxWidth: 250)
                Spacer(minLength: 8)
                WaveView(values: snapshot?.waveform ?? [])
                    .frame(height: 96)
                    .opacity(isActive ? 1 : 0.35)
                    .accessibilityHidden(true)
                statusRow.padding(.top, 8)
                debugDetails
                Spacer(minLength: 8)
                notes
                buttons
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .foregroundColor(.white)
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active: model.returnedToForeground()
            case .inactive: model.leftForeground(background: false)
            case .background: model.leftForeground(background: true)
            @unknown default: model.leftForeground(background: true)
            }
        }
    }

    // MARK: What the state means on screen

    private var snapshot: EngineSnapshot? {
        if case .active(let s) = model.state { return s }
        return nil
    }

    private var isActive: Bool {
        switch model.state {
        case .starting, .active: return true
        default: return false
        }
    }

    private var title: String {
        switch model.state {
        case .ready, .requestingAccess: return AppInfo.name
        case .accessDenied: return "Allow camera access in Settings."
        case .starting: return "Gently cover the rear camera and flash."
        case .active(let s):
            switch s.phase {
            case .waitingForFinger: return "Gently cover the rear camera and flash."
            case .settling: return "Hold still. Don’t press hard."
            case .measuring, .finished: return "Measuring…"
            case .weakSignal: return "Keep still and rest your finger lightly."
            }
        case .result: return "Your pulse"
        case .noResult: return "Couldn’t get a clear reading. Try again."
        }
    }

    private var detail: String? {
        guard case .noResult(let reason) = model.state else { return nil }
        switch reason {
        case .timedOut: return nil
        case .interrupted: return "The measurement was interrupted."
        case .overheated: return "Your iPhone is too warm. Let it cool down first."
        case .flashUnavailable: return "The flash isn’t available right now."
        case .cameraUnavailable, .cameraError: return "The camera isn’t available right now."
        }
    }

    private var number: String {
        if case .result(let r) = model.state { return String(r.bpm) }
        if let live = snapshot?.liveBPM { return String(live) }
        return "—"
    }

    private var caption: String {
        snapshot?.liveBPM != nil ? "BPM so far" : "BPM"
    }

    private var progress: Double {
        if case .result = model.state { return 1 }
        guard let s = snapshot, s.targetSeconds > 0 else { return 0 }
        return s.cleanSeconds / s.targetSeconds
    }

    // MARK: Parts

    private var guidance: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
            if let detail { Text(detail).font(.body).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity, minHeight: 72)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var statusRow: some View {
        if let s = snapshot, s.phase == .measuring || s.phase == .weakSignal {
            HStack {
                Text("Signal: " + signalLabel(s))
                Spacer()
                Text("\(Int((s.targetSeconds - s.cleanSeconds).rounded(.up))) s left").monospacedDigit()
            }
            .font(.headline)
        } else {
            Text(" ").font(.headline).accessibilityHidden(true)
        }
    }

    /// Describes the recording, never the person.
    private func signalLabel(_ s: EngineSnapshot) -> String {
        guard let q = s.quality else { return "checking" }
        if s.phase == .weakSignal || q < 0.3 { return "weak" }
        return q < 0.6 ? "fair" : "good"
    }

    @ViewBuilder private var notes: some View {
        if isActive {
            Text("The flash may feel warm. Lift your finger if uncomfortable.")
                .font(.footnote).multilineTextAlignment(.center).padding(.bottom, 12)
        } else if model.state == .ready {
            Text("This app is not a medical device and is not for diagnosis or treatment. Talk to a doctor before making medical decisions. In an emergency, call your local emergency number.")
                .font(.footnote).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.state {
        case .ready: BigButton("Measure pulse") { model.measure() }
        case .requestingAccess: BigButton("Measure pulse") {}.disabled(true).opacity(0.5)
        case .starting, .active: BigButton("Cancel", filled: false) { model.cancel() }
        case .result: BigButton("Measure again") { model.measure() }
        case .noResult: BigButton("Try again") { model.measure() }
        case .accessDenied:
            VStack(spacing: 10) {
                BigButton("Open Settings") { model.openSettings() }
                BigButton("Back", filled: false) { model.backToReady() }
            }
        }
    }

    // MARK: Debug

    @ViewBuilder private var debugBar: some View {
        #if DEBUG
        HStack {
            Button("Details") { showsDetails.toggle() }
            Spacer()
            Button("Test log") { showsLog = true }.disabled(model.controller.isRunning)
        }
        .font(.footnote.weight(.semibold))
        .frame(minHeight: 32)
        .sheet(isPresented: $showsLog) { TestLogView(log: model.testLog, controller: model.controller) }
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder private var debugDetails: some View {
        #if DEBUG
        if showsDetails { DebugDetails(state: model.state, snapshot: model.controller.lastSnapshot) }
        #else
        EmptyView()
        #endif
    }
}

enum Theme {
    static let top = Color(red: 0.72, green: 0.06, blue: 0.16)
    static let bottom = Color(red: 0.32, green: 0.02, blue: 0.09)
}

struct BigButton: View {
    let title: String
    let filled: Bool
    let action: () -> Void

    init(_ title: String, filled: Bool = true, action: @escaping () -> Void) {
        self.title = title; self.filled = filled; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 58)
                .foregroundColor(filled ? Theme.bottom : .white)
                .background(RoundedRectangle(cornerRadius: 16).fill(filled ? Color.white : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white, lineWidth: filled ? 0 : 2))
        }
        .buttonStyle(.plain)
    }
}

/// One mark for each clean second. Marks fill only when the signal is usable.
struct PulseDial: View {
    let number: String
    let caption: String
    let progress: Double
    private let marks = 28

    var body: some View {
        ZStack {
            ForEach(0..<marks, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(Double(i) + 0.5 < progress * Double(marks) ? 1 : 0.25))
                    .frame(width: 7, height: 24)
                    .offset(y: -110)
                    .rotationEffect(.degrees(Double(i) / Double(marks) * 360))
            }
            VStack(spacing: 0) {
                Text(number)
                    .font(.system(size: 84, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(caption).font(.title3.weight(.medium))
            }
        }
        .frame(width: 250, height: 250)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number == "—" ? "No reading yet" : "\(number) \(caption)")
        .accessibilityValue("\(Int(progress * 100)) percent complete")
    }
}

/// Draws the filtered camera signal. Shows a flat line when no pulse is recognised.
struct WaveView: View {
    let values: [Double]

    var body: some View {
        GeometryReader { area in
            Path { path in
                let w = area.size.width, h = area.size.height
                guard values.count > 1, let peak = values.map({ abs($0) }).max(), peak > 0 else {
                    path.move(to: CGPoint(x: 0, y: h / 2))
                    path.addLine(to: CGPoint(x: w, y: h / 2))
                    return
                }
                for (i, v) in values.enumerated() {
                    let point = CGPoint(x: w * CGFloat(i) / CGFloat(values.count - 1),
                                        y: h / 2 - CGFloat(v / peak) * (h / 2 - 3))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}
