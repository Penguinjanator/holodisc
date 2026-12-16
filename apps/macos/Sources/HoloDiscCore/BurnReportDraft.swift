import Foundation

/// A handoff to the report page, never a submission. Only BurnHistory's diagnostic
/// fields go in the fragment. URLs sent to the server contain just the outcome.
public struct BurnReportDraft: Sendable {
    public let details: String
    public let failed: Bool
    public var feedback: BurnHistory.Feedback?

    public init(details: String, feedback: BurnHistory.Feedback? = nil, failed: Bool = false) {
        self.failed = failed
        self.feedback = feedback
        self.details = Self.diagnostics(details)
    }

    public init(entry: BurnHistory.Entry?, fallback: String = "", failed: Bool = false, rings: Bool = false) {
        self.init(details: entry?.details ?? fallback, feedback: rings ? .rings : entry?.feedback,
                  failed: failed || entry?.summary.hasPrefix("Failed ·") == true)
    }

    /// Describe only the receipt that will travel with this draft. A failed
    /// probe can still have a selected writer, but no disc model.
    public var setupSummary: String {
        let lines = details.split(separator: "\n")
        func value(_ prefix: String) -> String? {
            guard let field = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            let text = field.dropFirst(prefix.count).prefix { $0 != "·" }.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text == "unknown" ? nil : text
        }
        let drive = value("Drive: ") ?? value("Selected writer: ")
        return [drive, value("Disc: "), value("Requested: ")].compactMap { $0 }.joined(separator: " · ")
    }

    public func url(includingDetails: Bool) -> URL {
        let result: String?
        if failed {
            result = "failed"
        } else {
            result = switch feedback {
            case .clear: "clear"
            case .rings: "rings"
            case .noneVisible: "blank"
            case .curved: "distorted"
            case .ghosting: "ghosting"
            case nil: nil
            }
        }
        let base = URL(string: "https://www.holodisc.app/report")!
        var link = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        if let result { link.queryItems = [URLQueryItem(name: "result", value: result)] }
        // URLSearchParams treats "+" as a space. Encode it even in DVD+R and
        // escape all separators so a field can never inject another parameter.
        if includingDetails, !details.isEmpty,
           let encoded = details.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            link.percentEncodedFragment = "details=" + encoded
        }
        return link.url ?? base
    }

    private static func diagnostics(_ text: String) -> String {
        // Keep the local receipt independent of what a browser may retain. Ignore
        // unknown lines in older receipts, raw diagnostics and path-like values.
        let fields = ["HoloDisc ", "Drive: ", "Selected writer: ", "Connection: ", "Disc: ", "Requested: ",
                      "Free blocks before burn: ", "Maximum speed: ", "Write command: ",
                      "BD-R polarity: ", "Drive speed (start/end): ", "Failed during: ", "Completed · Verified sectors: ",
                      "Stock: ", "Design: ", "Light: ", "Test: ", "Source: ISO", "Elapsed: "]
        let lines = text.split(separator: "\n").compactMap { part -> String? in
            let line = String(part)
            guard line.count <= 256, line.rangeOfCharacter(from: .controlCharacters) == nil,
                  !line.contains("@"), !line.contains("\\"), !line.contains("://"),
                  line.range(of: #"(?i)\b(serial|uuid|s/n)\b"#, options: .regularExpression) == nil else { return nil }
            if line.hasPrefix("Error: ") {
                // Older histories can contain raw failures. Retain the drive's
                // numeric code or MMC command, never an arbitrary error message.
                let commands = #"CLOSE TRACK|CLOSE SESSION|FINALIZE|SYNCHRONIZE CACHE|WRITE\(1[02]\)|READ\(10\)|SEND OPC INFORMATION|SET STREAMING"#
                let codes = #"[0-9a-f]{1,2}/[0-9a-f]{2}/[0-9a-f]{2}|IOReturn 0x[0-9a-f]{8} status [0-9]+|LBA [0-9]+"#
                let causes = "incomplete track|power calibration area error|invalid address for write|invalid field in CDB|incompatible format|verification failed|write error|short transfer"
                guard let pattern = try? NSRegularExpression(pattern: #"(?i)\b(?:\#(commands)|\#(codes)|\#(causes))(?!\w)"#) else { return nil }
                let tokens = pattern.matches(in: line, range: NSRange(line.startIndex..., in: line))
                    .compactMap { Range($0.range, in: line).map { String(line[$0]) } }
                return tokens.isEmpty ? nil : "Error: " + tokens.joined(separator: " · ")
            }
            guard fields.contains(where: line.hasPrefix) || line == "Cancelled" else { return nil }
            // Only allow slashes from the known numeric data and units.
            let cleaned = line.replacingOccurrences(of: "start/end", with: "")
                .replacingOccurrences(of: "B/s", with: "")
                .replacingOccurrences(of: #"[0-9]+/[0-9]+"#, with: "", options: .regularExpression)
            return cleaned.contains("/") ? nil : line
        }
        return String(lines.joined(separator: "\n").prefix(1500))
    }
}
