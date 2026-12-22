import Foundation

/// A detected usage-limit state for a running session. Best-effort: parsed from
/// the terminal output, so `resetText` is whatever the CLI printed (e.g.
/// "8:50 PM") and may be absent.
struct UsageLimitInfo: Equatable {
    let resetText: String?
    let detectedAt: Date

    /// Short sidebar/status label, e.g. "limited · resets 8:50 PM".
    var badgeText: String {
        if let resetText, !resetText.isEmpty {
            return "limited · resets \(resetText)"
        }
        return "limited"
    }

    /// The reset moment as an actual date, so we can wake the session back up.
    ///
    /// The CLI only prints a clock time ("8:50 PM"), so we resolve it to the next
    /// occurrence of that time after the limit was hit — if the hour already passed
    /// today, the reset is tomorrow. Nil when the CLI printed no time at all, in
    /// which case we deliberately do NOT guess: auto-resume stays off rather than
    /// poking the agent on a made-up schedule.
    var resetAt: Date? {
        guard let resetText, !resetText.isEmpty else { return nil }

        let normalized = resetText
            .replacingOccurrences(of: "\u{202F}", with: " ")   // narrow no-break space
            .trimmingCharacters(in: .whitespaces)
            .uppercased()
            // Ensure a space before AM/PM ("3:50AM" → "3:50 AM") so "h:mm a" parses.
            .replacingOccurrences(of: "([0-9])(AM|PM)", with: "$1 $2", options: .regularExpression)

        var comps: DateComponents?
        for format in ["h:mm a", "ha", "h a"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = format
            if let d = df.date(from: normalized) {
                comps = Calendar.current.dateComponents([.hour, .minute], from: d)
                break
            }
        }
        guard let comps, let hour = comps.hour else { return nil }

        let cal = Calendar.current
        var target = cal.dateComponents([.year, .month, .day], from: detectedAt)
        target.hour = hour
        target.minute = comps.minute ?? 0
        target.second = 0
        guard let candidate = cal.date(from: target) else { return nil }

        // Reset times are always in the future relative to hitting the limit.
        return candidate > detectedAt ? candidate : candidate.addingTimeInterval(86_400)
    }
}

/// Whether Nexus should automatically nudge a rate-limited session back to work
/// once its limit resets. On unless the user turns it off (Settings → Usage).
enum AutoResume {
    static let defaultsKey = "autoResumeAfterLimit"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// A limit message can still be sitting on screen after we resume, so without a
    /// cooldown the detector would re-fire and nudge in a loop.
    static let cooldown: TimeInterval = 900   // 15 min

    /// Small delay past the stated reset so we don't race the server's clock.
    static let grace: TimeInterval = 30

    static let nudge = "Your usage limit has reset. Continue where you left off."
}
