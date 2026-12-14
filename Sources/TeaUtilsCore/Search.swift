import Foundation

// Pure: Foundation only. Copied from mac-utils' MacUtilsCore/Search.swift.

/// How the clipboard history popup (and `clip list --search`) matches a query.
public enum SearchMode: String, CaseIterable, Sendable {
    /// Every whitespace-separated term appears as a substring. Keeps history order.
    case exact
    /// Every term appears as a subsequence (fzf-style); results are ranked by match quality.
    case fuzzy
    /// The query is a regular expression (`^`/`$` match at line boundaries). Keeps history
    /// order; an invalid pattern (e.g. half-typed) falls back to `exact`.
    case regexp
}

/// A compiled search query. All matching is case-insensitive.
public struct SearchQuery {
    public let mode: SearchMode
    public let isEmpty: Bool
    private let terms: [String]
    private let fuzzyTerms: [[Unicode.Scalar]]
    private let regex: NSRegularExpression?

    /// Fuzzy matching only looks at this many characters of each item, so long items
    /// can't make typing laggy. The title (start of the text) is always within it.
    public static let fuzzyScanLimit = 5_000

    public init(_ query: String, mode: SearchMode) {
        self.mode = mode
        terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        fuzzyTerms = terms.map { Array($0.unicodeScalars) }
        isEmpty = terms.isEmpty
        // ^ and $ match at line ends: items (and the text searched for them) span several lines.
        regex = mode == .regexp && !isEmpty
            ? try? NSRegularExpression(pattern: query, options: [.caseInsensitive, .anchorsMatchLines]) : nil
    }

    /// nil when `text` doesn't match. Higher is better; exact and regexp matches all score 0.
    public func score(_ text: String) -> Int? {
        if isEmpty { return 0 }
        switch mode {
        case .regexp where regex != nil:
            return regex!.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil ? 0 : nil
        case .exact, .regexp:
            let hay = text.lowercased()
            return terms.allSatisfy { hay.contains($0) } ? 0 : nil
        case .fuzzy:
            let hay = Array(String(text.prefix(Self.fuzzyScanLimit)).lowercased().unicodeScalars)
            var total = 0
            for term in fuzzyTerms {
                guard let s = Self.fuzzyScore(term, in: hay) else { return nil }
                total += s
            }
            return total
        }
    }

    /// Matching items, best first; equal scores keep their original order.
    public func filter<T>(_ items: [T], text: (T) -> String) -> [T] {
        if isEmpty { return items }
        let scored = items.enumerated().compactMap { i, item in score(text(item)).map { (i, $0, item) } }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.2)
    }

    // MARK: Fuzzy scoring (after fzf's v1 algorithm)

    private static let scoreMatch = 16
    private static let gapStart = -3
    private static let gapExtension = -1
    private static let bonusBoundary = 8
    private static let bonusConsecutive = 4
    private static let firstCharMultiplier = 2

    /// Finds the first place `pattern` occurs as a subsequence, tightens it to the shortest
    /// window ending there, then scores it: matched characters, word-boundary and
    /// consecutive-run bonuses, gap penalties.
    static func fuzzyScore(_ pattern: [Unicode.Scalar], in text: [Unicode.Scalar]) -> Int? {
        guard !pattern.isEmpty else { return 0 }
        guard pattern.count <= text.count else { return nil }

        var pi = 0, end = -1
        for i in text.indices where text[i] == pattern[pi] {
            pi += 1
            if pi == pattern.count { end = i; break }
        }
        guard end >= 0 else { return nil }

        pi = pattern.count - 1
        var start = end
        var i = end
        while i >= 0 {
            if text[i] == pattern[pi] {
                if pi == 0 { start = i; break }
                pi -= 1
            }
            i -= 1
        }

        var score = 0, pj = 0, inGap = false, chunkBonus = 0, prev = -2
        for k in start...end {
            if pj < pattern.count, text[k] == pattern[pj] {
                var bonus = boundaryBonus(text, k)
                if prev == k - 1 {
                    // A run keeps the boundary bonus of where it started.
                    chunkBonus = max(chunkBonus, bonus, bonusConsecutive)
                    bonus = chunkBonus
                } else {
                    chunkBonus = bonus
                }
                score += scoreMatch + (pj == 0 ? bonus * firstCharMultiplier : bonus)
                prev = k
                pj += 1
                inGap = false
            } else {
                score += inGap ? gapExtension : gapStart
                inGap = true
            }
        }
        return score
    }

    private static func boundaryBonus(_ text: [Unicode.Scalar], _ i: Int) -> Int {
        guard i > 0 else { return bonusBoundary }
        let p = text[i - 1].properties
        return p.isAlphabetic || p.numericType != nil ? 0 : bonusBoundary
    }
}
