import Foundation

public enum JournalKind: String, CaseIterable, Sendable {
    case task, done, event, note, migrated, cancelled

    fileprivate var marker: String {
        switch self {
        case .task: return "- [ ]"
        case .done: return "- [x]"
        case .event: return "- ○"
        case .note: return "- —"
        case .migrated: return "- [>]"
        case .cancelled: return "- [-]"
        }
    }
}

public struct JournalEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let day: String
    public let text: String
    public let kind: JournalKind
    public let lineIndex: Int
    public let rawLine: String
    public let linkedDay: String?
    public let transferID: String?
    public let source: JournalSource?
    let plan: JournalPlan

    public var deferrals: Int { plan.deferrals }
    public var step: String? { plan.step }
    public var stepDone: Bool { plan.done }
    public var isStepSuggested: Bool {
        kind == .task && deferrals >= 2 && step == nil && !plan.skipped
    }
}

public struct JournalProgress: Equatable, Sendable {
    public let done: Int
    public let total: Int
    public let pending: Int
    public let migrated: Int
    public let cancelled: Int
    public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }

    public init(entries: [JournalEntry]) {
        var counts: [JournalKind: Int] = [:]
        for entry in entries {
            counts[entry.kind, default: 0] += 1
        }
        done = counts[.done, default: 0]
        pending = counts[.task, default: 0]
        total = done + pending
        migrated = counts[.migrated, default: 0]
        cancelled = counts[.cancelled, default: 0]
    }
}

public enum JournalMarkdown {
    public static func isValidDay(_ day: String) -> Bool {
        guard day.utf8.count == 10,
              let date = day.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#),
              let year = Int(date.1), year > 0,
              let month = Int(date.2), (1...12).contains(month),
              let number = Int(date.3) else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[month - 1]).contains(number)
    }

    public static func entries(in content: String, day: String) -> [JournalEntry] {
        guard isValidDay(day) else { return [] }
        var result: [JournalEntry] = []
        scan(content) { index, raw in
            let body = raw.drop(while: \.isWhitespace)
            guard body.hasPrefix("- ") else { return }
            let kind = body.hasPrefix("- [X]") ? .done : JournalKind.allCases.first { body.hasPrefix($0.marker) }
            guard let kind else { return }
            let detail = body.dropFirst(kind.marker.count)
            guard detail.first?.isWhitespace == true else { return }

            var text = detail.trimmingCharacters(in: .whitespaces)[...]
            let storedPlan = JournalPlan.pop(from: &text)
            let transferID = popTransfer(from: &text)
            let source = popSource(from: &text)
            let linkedDay = source != nil && transferID == nil ? nil
                : popLink(from: &text, arrow: kind == .migrated ? "→" : "←")
            var incoming = linkedDay
            if kind == .migrated, linkedDay != nil {
                incoming = popLink(from: &text, arrow: "←")
            }
            let plan = storedPlan ?? JournalPlan(deferrals: incoming.map { $0 < day ? 1 : 0 } ?? 0)
            guard !text.isEmpty else { return }
            result.append(JournalEntry(
                id: "\(day):\(index)", day: day, text: String(text), kind: kind, lineIndex: index,
                rawLine: String(raw), linkedDay: linkedDay, transferID: transferID, source: source, plan: plan
            ))
        }
        return result
    }

    private static func popTransfer(from text: inout Substring) -> String? {
        guard text.hasSuffix("-->"),
              let token = text.firstMatch(of: #/ <!-- snapnote-transfer:([A-Za-z0-9_.-]+) -->$/#) else { return nil }
        text = text[..<token.range.lowerBound]
        return String(token.1)
    }

    private static func popSource(from text: inout Substring) -> JournalSource? {
        guard text.hasSuffix("-->"),
              let token = text.firstMatch(of: #/ <!-- snapnote-source:([A-Za-z0-9+/=]+) -->$/#),
              let source = JournalSource.fromMetadata(token.1) else { return nil }
        text = text[..<token.range.lowerBound]
        return source
    }

    private static func popLink(from text: inout Substring, arrow: String) -> String? {
        guard let link = text.firstMatch(of: #/ ([←→]) \[\[([0-9-]{10})\]\]$/#),
              link.1 == arrow, isValidDay(String(link.2)) else { return nil }
        text = text[..<link.range.lowerBound]
        return String(link.2)
    }

    public static func line(
        kind: JournalKind, text: String, linkedDay: String? = nil, transferID: String? = nil,
        source: JournalSource? = nil
    ) -> String {
        var result = "\(kind.marker) \(singleLine(text))"
        if let linkedDay, isValidDay(linkedDay) {
            result += " \(kind == .migrated ? "→" : "←") [[\(linkedDay)]]"
        }
        if let metadata = source?.metadata {
            result += " <!-- snapnote-source:\(metadata) -->"
        }
        if let transferID, transferID.wholeMatch(of: #/[A-Za-z0-9_.-]+/#) != nil {
            result += " <!-- snapnote-transfer:\(transferID) -->"
        }
        return result
    }

    /// Leave the incoming link on an intermediate day when a task moves again.
    public static func migrating(_ entry: JournalEntry, to day: String, transferID: String) -> String {
        let source = entry.linkedDay.map { " ← [[\($0)]]" } ?? ""
        return line(kind: .migrated, text: entry.text + source, linkedDay: day,
                    transferID: transferID, source: entry.source) + entry.plan.suffix
    }

    public static func replacing(_ entry: JournalEntry, in content: String, with line: String) -> String? {
        guard !line.isEmpty, !line.contains(where: \.isNewline), scan(line) else { return nil }
        var target: Range<String.Index>?
        scan(content) { index, raw in
            // Swift string equality permits Unicode normalization changes. Check the original bytes.
            guard index == entry.lineIndex, raw.utf8.elementsEqual(entry.rawLine.utf8) else { return }
            target = raw.drop(while: \.isWhitespace).startIndex..<raw.endIndex
        }
        guard let target else { return nil }
        return content.replacingCharacters(in: target, with: line)
    }

    public static func appending(_ line: String, to content: String, day: String) -> String {
        guard isValidDay(day), !line.isEmpty, !line.contains(where: \.isNewline),
              scan(content), scan(line) else { return content }
        if content.isEmpty { return "# \(day)\n\n\(line)\n" }
        let newline = content.first(where: \.isNewline).map(String.init) ?? "\n"
        let separator = content.last?.isNewline == true ? "" : newline
        return content + separator + line + newline
    }

    private static let shortcuts: [(String, JournalKind)] = [
        ("- [ ]", .task), ("- [x]", .done), ("- [X]", .done), ("- ○", .event), ("- —", .note),
        ("●", .task), (".", .task), ("×", .done), ("○", .event), ("o", .event), ("—", .note), ("-", .note)
    ]

    public static func rapid(_ text: String, fallback: JournalKind) -> (kind: JournalKind, text: String)? {
        let input = singleLine(text)
        guard !input.isEmpty else { return nil }
        for (prefix, kind) in shortcuts where input.hasPrefix(prefix) {
            let rest = input.dropFirst(prefix.count)
            guard !rest.isEmpty else { return nil }
            if rest.first?.isWhitespace == true {
                return (kind, String(rest.drop(while: \.isWhitespace)))
            }
        }
        return (fallback, input)
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// All operations share the same line boundaries and Markdown scope. Return false if a
    /// new entry at EOF would be swallowed by an unclosed code fence or HTML comment.
    @discardableResult
    private static func scan(_ content: String, visit: (Int, Substring) -> Void = { _, _ in }) -> Bool {
        var fence: Substring?
        var inComment = false
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, raw) in lines.enumerated() {
            let indent = raw.prefix(while: { $0 == " " })
            let body = raw.dropFirst(indent.count)
            let indentedCode = indent.count >= 4 || body.first == "\t"
            if let marker = fence {
                if !indentedCode, body.hasPrefix(marker),
                   body.drop(while: { $0 == marker.first }).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
                continue
            }
            if !inComment {
                if indentedCode { continue }
                if body.hasPrefix("```") || body.hasPrefix("~~~") {
                    fence = body.prefix(while: { $0 == body.first })
                    continue
                }
            }
            let startedInComment = inComment
            var rest = body
            // The metadata's closing delimiter must not mask an unterminated user comment.
            if !inComment {
                let plan = JournalPlan.pop(from: &rest)
                _ = popTransfer(from: &rest)
                _ = popSource(from: &rest)
                if let step = plan?.step, step.contains("<!--") {
                    rest = (String(rest) + " " + step)[...]
                }
            }
            while let delimiter = rest.range(of: inComment ? "-->" : "<!--") {
                inComment.toggle()
                rest = rest[delimiter.upperBound...]
            }
            if !startedInComment && !inComment { visit(index, raw) }
        }
        return fence == nil && !inComment
    }
}
