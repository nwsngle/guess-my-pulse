import Foundation

/// One line of the test CSV. Contains no name, image or raw signal.
public struct TestLogRow: Equatable {
    public var sessionID = ""
    public var attempt = 1
    public var participant = ""
    public var deviceModel = ""
    public var osVersion = ""
    public var build = ""
    public var condition = ""
    public var referenceDevice = ""
    public var referenceBPM: Int?
    public var appBPM: Int?
    public var validSeconds = 0.0
    public var elapsedSeconds = 0.0
    public var outcome = ""
    public var rejection = ""
    public init() {}

    public var line: String {
        func text(_ value: Int?) -> String { value.map { String($0) } ?? "" }
        var error: Int?
        if let r = referenceBPM, let a = appBPM { error = abs(a - r) }
        var fields: [String] = [sessionID, String(attempt), participant, deviceModel, osVersion, build]
        fields += [condition, referenceDevice, text(referenceBPM), text(appBPM), text(error)]
        fields += [String(format: "%.1f", validSeconds), String(format: "%.1f", elapsedSeconds), outcome, rejection]
        return fields.map { Self.escape($0) }.joined(separator: ",")
    }

    static func escape(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        return flat.contains(",") || flat.contains("\"") ? "\"" + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : flat
    }
}

/// Text of the CSV file. Existing lines are kept; only the same attempt is replaced.
public struct TestLog: Equatable {
    public static let header = "session_id,attempt_no,participant_code,device_model,ios_version,build,condition,reference_device,reference_bpm,app_bpm,abs_error_bpm,valid_seconds,elapsed_seconds,outcome,rejection_reason"
    public private(set) var lines: [String]

    public init(text: String = "") {
        lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { $0 != Self.header }
    }
    public var count: Int { lines.count }
    public var text: String { ([Self.header] + lines).joined(separator: "\n") + "\n" }

    public mutating func upsert(_ row: TestLogRow) {
        let key = TestLogRow.escape(row.sessionID) + "," + String(row.attempt) + ","
        if let i = lines.firstIndex(where: { $0.hasPrefix(key) }) { lines[i] = row.line } else { lines.append(row.line) }
    }

    /// Random code without look-alike characters.
    public static func randomCode(_ prefix: String, length: Int = 4) -> String {
        prefix + "-" + String((0..<length).map { _ in "ABCDEFGHJKMNPQRSTUVWXYZ23456789".randomElement()! })
    }
}
