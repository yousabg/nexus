import Foundation

/// Best-effort parsing of a usage-limit notice out of terminal output.
///
/// Both CLIs print a human-readable line when the rate/usage limit is hit. We
/// look for that line and try to pull out the reset time. This is deliberately
/// conservative — it requires an explicit "limit reached"-style phrase so normal
/// output that merely contains the word "limit" doesn't trigger a false badge.
enum UsageLimitDetector {
    // Require phrasing that means the limit was actually *hit* — not merely a
    // mention of limits (e.g. plan/promo blurbs that say "weekly usage limit").
    private static let limitPhrases = [
        "limit reached",            // "usage limit reached", "5-hour limit reached", "session limit reached"
        "rate limit reached",
        "reached your usage limit",
        "you've hit your usage limit",
        "you have hit your usage limit",
        "usage limit exceeded",
        "hit your session limit",   // Claude Code: "You've hit your session limit · resets 3:50am"
        "reached your session limit",
    ]

    private static let resetTimePattern = try! NSRegularExpression(
        pattern: "(?:reset|resets|again|back)\\D{0,20}?(\\d{1,2}(?::\\d{2})?\\s?(?:am|pm))",
        options: [.caseInsensitive]
    )

    /// Current Claude Code wording names the window: "You've hit your 5-hour
    /// limit · resets 4am", "You've hit your weekly limit · resets 7pm". Match
    /// any "hit/reached your <window> limit" rather than enumerating windows.
    private static let hitLimitPattern = try! NSRegularExpression(
        pattern: "(?:hit|reached) your [a-z0-9 -]{0,24}limit",
        options: [.caseInsensitive]
    )

    static func detect(in text: String) -> UsageLimitInfo? {
        let lower = text.lowercased()
        let hit = limitPhrases.contains(where: lower.contains)
            || hitLimitPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        guard hit else { return nil }
        return UsageLimitInfo(resetText: resetTime(in: text), detectedAt: Date())
    }

    private static func resetTime(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard
            let match = resetTimePattern.firstMatch(in: text, range: range),
            let timeRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[timeRange])
    }
}
