import Foundation

/// The original selection stays intact even when the single-line task is edited.
public struct JournalSource: Codable, Equatable, Sendable {
    public let filename: String
    public let quote: String
    public let location: Int
    public let title: String

    public init(filename: String, quote: String, location: Int, title: String) {
        self.filename = filename
        self.quote = quote
        self.location = location
        self.title = title
    }

    static func validFilename(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        name != "." && name != ".." &&
        name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil
    }

    var isValid: Bool {
        Self.validFilename(filename) && location >= 0 && location <= Int.max - quote.utf16.count &&
        !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// NSTextView uses UTF-16 offsets. After a shift, even overlapping matches are ambiguous.
    public func range(in content: String) -> NSRange? {
        guard isValid else { return nil }
        let text = content as NSString
        let expected = NSRange(location: location, length: quote.utf16.count)
        if location <= text.length - expected.length,
           text.range(of: quote, options: .literal, range: expected) == expected {
            return expected
        }
        let first = text.range(of: quote, options: .literal)
        guard first.location != NSNotFound,
              text.range(of: quote, options: [.literal, .backwards]) == first else { return nil }
        return first
    }

    // Base64 keeps newlines, comment delimiters and arbitrary filenames out of the Markdown syntax.
    var metadata: String? {
        guard isValid else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self).base64EncodedString()
    }

    static func fromMetadata(_ token: Substring) -> JournalSource? {
        guard let data = Data(base64Encoded: String(token)),
              let source = try? JSONDecoder().decode(Self.self, from: data),
              source.isValid else { return nil }
        return source
    }
}
