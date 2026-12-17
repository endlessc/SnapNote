import Foundation

/// Stored on the task itself, so equal titles and edits cannot mix two tasks' histories.
struct JournalPlan: Equatable, Sendable {
    var deferrals: Int
    var step: String?
    var done = false
    var skipped = false

    func moved(from day: String, to target: String) -> Self {
        var next = self
        next.deferrals = target > day ? min(deferrals, Int.max - 1) + 1 : 0
        return next
    }

    // Zero or one move is already expressed by the date link. Keep those lines
    // byte-compatible with earlier versions unless a step or dismissal is present.
    var suffix: String {
        let state: String
        if step != nil { state = done ? "done" : "step" }
        else if skipped { state = "skip" }
        else if deferrals >= 2 { state = "ask" }
        else { return "" }
        let marker = " <!-- snapnote-plan:\(deferrals):\(state) -->"
        guard let step else { return marker }
        return marker + Self.label(done: done) + step
    }

    private static func label(done: Bool) -> String {
        done ? " · 下一步：✓ " : " · 下一步："
    }

    /// Only consume a complete, recognized suffix. Ordinary “下一步” prose stays literal.
    static func pop(from text: inout Substring) -> Self? {
        guard let start = text.range(of: " <!-- snapnote-plan:", options: .backwards)?.lowerBound,
              let parts = text[start...].wholeMatch(of: #/ <!-- snapnote-plan:([0-9]+):(ask|skip|step|done) -->(.*)/#),
              let count = Int(parts.1) else { return nil }
        var plan = Self(deferrals: count)
        switch parts.2 {
        case "ask", "skip":
            guard parts.3.isEmpty else { return nil }
            plan.skipped = parts.2 == "skip"
        default:
            plan.done = parts.2 == "done"
            let prefix = label(done: plan.done)
            guard parts.3.hasPrefix(prefix) else { return nil }
            let body = parts.3.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, !body.contains("<!-- snapnote-") else { return nil }
            plan.step = body
        }
        text = text[..<start]
        return plan
    }
}
