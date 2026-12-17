import Foundation

/// A preview and a write use the same interpretation. Dates select a file; everything
/// else stays readable in Markdown, even when opened outside SnapNote.
public struct RapidInput: Equatable, Sendable {
    public let day: String
    public let kind: JournalKind
    public let text: String
    public let important: Bool
    public let tags: [String]
    public let time: String?
    public let recognized: Bool

    public static func parse(
        _ raw: String, fallback: JournalKind, selectedDay: String, today: String, explicitKind: Bool = false
    ) -> RapidInput? {
        guard JournalMarkdown.isValidDay(selectedDay),
              let original = JournalMarkdown.rapid(raw, fallback: fallback) else { return nil }
        // Distinguish an explicit task marker from the default task kind.
        let singleLine = raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let fixedKind = explicitKind || singleLine != original.text
        var rest = original.text[...]
        var important = false
        var labels: [String] = []

        func modifiers() {
            while !rest.isEmpty {
                if !important, startsWithPriority(rest) {
                    important = true
                    rest = rest.dropFirst().drop(while: \.isWhitespace)
                } else if let tag = rest.prefixMatch(of: #/[#＃]([\p{L}\p{N}_][\p{L}\p{N}_/-]*)(?:\s+|$)/#) {
                    labels.append("#" + tag.1)
                    rest = rest[tag.range.upperBound...]
                } else {
                    break
                }
            }
        }

        modifiers()
        let date = datePrefix(rest, today: today)
        if let date {
            rest = rest.dropFirst(date.count).drop(while: \.isWhitespace)
            modifiers()
        }
        let clock = timePrefix(rest)
        if let clock {
            rest = rest.dropFirst(clock.count).drop(while: \.isWhitespace)
            modifiers()
        }
        // Never discard a bare date/time, or silently reschedule an invalid timed entry.
        let invalidTime = clock == nil && rest.prefixMatch(of: #/(?:凌晨|早上|上午|中午|下午|傍晚|晚上|早|晚)?[0-9０-９零〇一二两三四五六七八九十]+[:：点时]/#) != nil
        if rest.isEmpty || invalidTime {
            return RapidInput(day: selectedDay, kind: original.kind, text: original.text,
                              important: isImportant(original.text), tags: tags(in: original.text),
                              time: nil, recognized: false)
        }

        let kind: JournalKind
        if fixedKind { kind = original.kind }
        else if clock != nil { kind = .event }
        else if important { kind = .task }
        else if !labels.isEmpty { kind = .note }
        else { kind = fallback }

        var components = important ? ["!"] : []
        if let clock { components.append(clock.value) }
        components += labels
        components.append(String(rest))
        let body = components.joined(separator: " ")
        let allLabels = tags(in: body)
        return RapidInput(day: date?.value ?? selectedDay, kind: kind, text: body,
                          important: important, tags: allLabels, time: clock?.value,
                          recognized: date != nil || clock != nil || important || !allLabels.isEmpty)
    }

    public static func tagRanges(in text: String) -> [Range<String.Index>] {
        guard text.contains("#") || text.contains("＃") else { return [] }
        return text.matches(of: #/(?:^|\s)([#＃][\p{L}\p{N}_][\p{L}\p{N}_/-]*)/#).map {
            $0.1.startIndex..<$0.1.endIndex
        }
    }

    public static func tags(in text: String) -> [String] {
        var seen = Set<String>()
        return tagRanges(in: text).compactMap {
            let tag = "#" + text[$0].dropFirst()
            return seen.insert(tag).inserted ? tag : nil
        }
    }

    public static func isImportant(_ text: String) -> Bool {
        startsWithPriority(text[...])
    }

    private static func startsWithPriority(_ text: Substring) -> Bool {
        text.prefixMatch(of: #/[!！](?:\s+|(?=[\p{Han}#＃]))/#) != nil
    }

    private typealias Prefix = (value: String, count: Int)

    private static func datePrefix(_ input: Substring, today: String) -> Prefix? {
        guard let first = input.first, first.isNumber || "今明后本这下周星".contains(first),
              let reference = JournalDay.date(today) else { return nil }
        var key: String
        let count: Int
        if let relative = input.prefixMatch(of: #/(今天|明天|后天)/#) {
            let shift = relative.1 == "今天" ? 0 : (relative.1 == "明天" ? 1 : 2)
            key = JournalDay.adding(shift, to: today)
            count = relative.0.count
        } else if let relative = input.prefixMatch(of: #/([今明])(?=[早晚])/#),
                  timePrefix(input.dropFirst()) != nil {
            key = relative.1 == "今" ? today : JournalDay.adding(1, to: today)
            count = 1
        } else if let weekday = input.prefixMatch(of: #/(下下|下|本|这)?(?:周|星期)([一二三四五六日天])/#) {
            // ISO weekday indices (Monday = 1); 日 and 天 both mean Sunday.
            let current = (JournalDay.calendar.component(.weekday, from: reference) + 5) % 7 + 1
            let target = weekday.2.first?.wholeNumberValue ?? 7
            let delta = target - current
            let weeks: Int
            switch weekday.1 {
            case "下下": weeks = 2
            case "下": weeks = 1
            case "本", "这": weeks = 0
            default: weeks = delta < 0 ? 1 : 0
            }
            key = JournalDay.adding(delta + weeks * 7, to: today)
            count = weekday.0.count
        } else if let iso = input.prefixMatch(of: #/([0-9０-９]{4})([-／/－])([0-9０-９]{1,2})\2([0-9０-９]{1,2})(?![0-9０-９._/-]|T[0-9])/#),
                  let year = number(iso.1), let month = number(iso.3), let day = number(iso.4) {
            key = String(format: "%04d-%02d-%02d", year, month, day)
            count = iso.0.count
        } else if let chinese = input.prefixMatch(of: #/(?:([0-9０-９〇零一二三四五六七八九]{4})年)?([0-9０-９零〇一二三四五六七八九十]{1,3})月([0-9０-９零〇一二三四五六七八九十]{1,3})[日号]/#),
                  let month = number(chinese.2), let day = number(chinese.3) {
            let year = chinese.1.flatMap(number) ?? JournalDay.calendar.component(.year, from: reference)
            key = String(format: "%04d-%02d-%02d", year, month, day)
            if chinese.1 == nil && key < today {
                key = String(format: "%04d-%02d-%02d", year + 1, month, day)
            }
            count = chinese.0.count
        } else {
            return nil
        }
        let after = input.dropFirst(count)
        guard JournalMarkdown.isValidDay(key), !after.isEmpty,
              after.prefixMatch(of: #/(?:[性的是、，。？！:：~～至]|到(?:周|星期)|会更好)/#) == nil else { return nil }
        return (key, count)
    }

    /// Decimal digits, including full-width forms, and Chinese tens (十、十二、二十三).
    private static func number(_ value: Substring) -> Int? {
        if let ten = value.firstIndex(of: "十") {
            let left = value[..<ten]
            let right = value[value.index(after: ten)...]
            guard left.count <= 1, right.count <= 1,
                  let tens = left.isEmpty ? 1 : left.first?.wholeNumberValue,
                  let ones = right.isEmpty ? 0 : right.first?.wholeNumberValue,
                  (1...9).contains(tens), (0...9).contains(ones) else { return nil }
            return tens * 10 + ones
        }
        var result = 0
        for digit in value {
            guard let n = digit.wholeNumberValue, (0...9).contains(n) else { return nil }
            result = result * 10 + n
        }
        return result
    }

    private static func timePrefix(_ input: Substring) -> Prefix? {
        guard let match = input.prefixMatch(of: #/(凌晨|早上|上午|中午|下午|傍晚|晚上|早|晚)?\s*([0-9０-９零〇一二两三四五六七八九十]{1,3})(?:[:：]([0-9０-９]{2})|[点时](钟|半|一刻|三刻|[0-9０-９零〇一二三四五六七八九十]{1,3}分|[0-9０-９]{2}|[二三四五]?十[一二三四五六七八九]?|[零〇][一二三四五六七八九])?)/#),
              var hour = number(match.2), hour < 24 else { return nil }
        let remainder = input[match.range.upperBound...]
        // Common Chinese prose can start with a quantity instead of a clock time.
        if match.1 == nil, match.3 == nil, match.4 == nil,
           input.prefixMatch(of: #/(?:一点(?:儿|点|也|都|小|想法|思考|感想|建议)|一时(?:间|兴起|半会|冲动)|[二两三四五六七八九十]点(?:建议|要求|总结|想法))/#) != nil {
            return nil
        }
        guard remainder.prefixMatch(of: #/[0-9０-９:：心钟]/#) == nil,
              !(match.4 == "钟" && remainder.hasPrefix("表")) else { return nil }
        let minute: Int
        if let digital = match.3, let value = number(digital) { minute = value }
        else if let chinese = match.4 {
            switch chinese {
            case "钟": minute = 0
            case "半": minute = 30
            case "一刻": minute = 15
            case "三刻": minute = 45
            default:
                guard let value = number(chinese.last == "分" ? chinese.dropLast() : chinese) else { return nil }
                minute = value
            }
        } else { minute = 0 }
        guard minute < 60 else { return nil }
        if let part = match.1 {
            guard (1...12).contains(hour) else { return nil }
            switch part {
            case "中午": if hour <= 6 { hour += 12 }
            case "下午", "傍晚", "晚上", "晚":
                guard hour != 12 else { return nil } // Midnight could refer to either day.
                hour += 12
            case "凌晨": if hour == 12 { hour = 0 }
            default: if hour == 12 { return nil }
            }
        }
        return (String(format: "%02d:%02d", hour, minute), match.0.count)
    }
}
