#if DEBUG
import PulseCore
import SwiftUI

/// Numbers for tuning. Not compiled into a release build.
struct DebugDetails: View {
    let state: SessionState
    let snapshot: EngineSnapshot

    private func text(_ value: Double?, _ format: String) -> String {
        guard let value else { return "—" }
        return String(format: format, value)
    }

    private var lines: [String] {
        let s = snapshot
        var out: [String] = []
        out.append("lens \(s.lens.rawValue)  fps \(text(s.fps, "%.1f"))  finger \(s.contact.rawValue)")
        out.append("source \(s.source?.name ?? "—")  quality \(text(s.quality, "%.2f"))")
        out.append("peaks \(text(s.peakBPM, "%.1f"))  autocorr \(text(s.correlationBPM, "%.1f"))  valid \(text(s.cleanSeconds, "%.1f")) s")
        out.append("last rejection \(rejection)")
        if let f = s.frame {
            out.append("R \(text(f.red, "%.0f")) G \(text(f.green, "%.0f")) B \(text(f.blue, "%.0f"))  clip R \(text(f.redClipped, "%.2f")) G \(text(f.greenClipped, "%.2f"))  tex \(text(f.texture, "%.3f"))")
        }
        return out
    }

    private var rejection: String {
        var parts: [String] = []
        if case .noResult(let reason) = state { parts.append(reason.rawValue) }
        if let r = snapshot.lastRejection { parts.append(r.rawValue) }
        return parts.isEmpty ? "—" : parts.joined(separator: " + ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(lines, id: \.self) { Text($0) }
        }
        .font(.system(size: 11, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
        .padding(.top, 8)
    }
}

/// Keeps one row per attempt. Writes a file only after the tester turns saving on.
/// The measurement code has no reference to this object.
final class TestLogModel: ObservableObject {
    @Published var participant = TestLog.randomCode("P")
    @Published var condition = "rest"
    @Published var referenceDevice = ""
    @Published private(set) var row: TestLogRow?
    @Published private(set) var log = TestLog()
    @Published var message = ""
    @Published var saves: Bool {
        didSet {
            UserDefaults.standard.set(saves, forKey: "saveTestLog")
            if saves { load(); store() }
        }
    }

    static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("pulse-tests.csv")

    private var sessionID = TestLog.randomCode("S", length: 6)
    private var attempt = 0

    init() {
        saves = UserDefaults.standard.bool(forKey: "saveTestLog")
        load()
    }

    func newParticipant() {
        participant = TestLog.randomCode("P")
        newSession()
    }

    private func newSession() {
        sessionID = TestLog.randomCode("S", length: 6)
        attempt = 0
    }

    func record(_ summary: AttemptSummary) {
        // A retry after a failed or cancelled attempt stays in the same session. After a result a new one begins.
        if row?.outcome == AttemptSummary.Outcome.result.rawValue && row?.sessionID == sessionID { newSession() }
        attempt += 1
        var r = TestLogRow()
        r.sessionID = sessionID
        r.attempt = attempt
        r.participant = participant
        r.deviceModel = PhoneModel.identifier
        r.osVersion = UIDevice.current.systemVersion
        r.build = AppInfo.build
        r.condition = condition
        r.appBPM = summary.bpm
        r.validSeconds = summary.validSeconds
        r.elapsedSeconds = summary.elapsedSeconds
        r.outcome = summary.outcome.rawValue
        r.rejection = summary.reason
        row = r
        message = ""
        store()
    }

    func setReference(_ bpm: Int) {
        guard var r = row else { return }
        r.referenceBPM = bpm
        r.referenceDevice = referenceDevice
        row = r
        message = saves ? "Saved." : "Kept for now. Turn on saving to write it to the file."
        store()
    }

    private func load() {
        if let text = try? String(contentsOf: Self.file, encoding: .utf8) { log = TestLog(text: text) }
    }

    private func store() {
        guard saves, let row else { return }
        log.upsert(row)
        do { try log.text.write(to: Self.file, atomically: true, encoding: .utf8) }
        catch { message = "Could not write the file: \(error.localizedDescription)" }
    }
}

struct TestLogView: View {
    @ObservedObject var log: TestLogModel
    let controller: SessionController
    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""
    @State private var lens = "auto"
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Last attempt") {
                    if let r = log.row {
                        Text("App: \(r.appBPM.map { String($0) } ?? "no result")  ·  attempt \(r.attempt)  ·  \(r.outcome)")
                        TextField("Reference BPM", text: $reference).keyboardType(.numberPad).focused($editing)
                        TextField("Reference device", text: $log.referenceDevice).focused($editing)
                        Button("Save reference") {
                            editing = false
                            if let bpm = Int(reference), (30...220).contains(bpm) { log.setReference(bpm); reference = "" }
                            else { log.message = "Enter a number from 30 to 220." }
                        }
                        if !log.message.isEmpty { Text(log.message).font(.footnote) }
                    } else {
                        Text("Finish a measurement first.")
                    }
                }
                Section("Next attempts") {
                    LabeledContent("Person code", value: log.participant)
                    Button("New person") { log.newParticipant() }
                    Picker("Condition", selection: $log.condition) {
                        Text("Rest").tag("rest")
                        Text("After walking").tag("after_walk")
                    }
                    Picker("Lens", selection: $lens) {
                        Text("Automatic").tag("auto")
                        ForEach(Lens.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                }
                Section("CSV file") {
                    Toggle("Save attempts on this iPhone", isOn: $log.saves)
                    if log.log.count > 0 {
                        Text("\(log.log.count) rows")
                        ShareLink("Export CSV", item: TestLogModel.file)
                    }
                }
            }
            .navigationTitle("Test log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { lens = controller.fixedLens?.rawValue ?? "auto" }
        .onChange(of: lens) { controller.fixedLens = Lens(rawValue: $0) }
    }
}
#endif
