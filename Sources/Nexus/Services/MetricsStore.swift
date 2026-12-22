import Foundation

/// Append-only local event log for operational metrics (session reliability,
/// approval wait time, comms bus health, etc.) — a stream, not a snapshot, so
/// it doesn't fit `JSONStore`'s whole-file load/save shape.
///
/// Storage strategy: raw events are kept in full for a recent window (bounded
/// by both size and age), which is all the panel's Today/7d/30d views ever
/// need. Anything older is folded into `metrics-daily.jsonl` — a handful of
/// compact per-day summary lines instead of the individual events — so
/// history for the "All time" view survives indefinitely at a small, roughly
/// constant storage cost instead of growing forever or being thrown away.
enum MetricsStore {
    private static var rawURL: URL { AppSupport.directory.appendingPathComponent("metrics.jsonl") }
    private static var rollupURL: URL { AppSupport.directory.appendingPathComponent("metrics-daily.jsonl") }
    private static let lock = NSLock()

    /// Raw log bounds — whichever is hit first triggers a fold. ~5MB is tens
    /// of thousands of events; 90 days comfortably covers every raw window
    /// the panel offers (Today/7d/30d) so those never need to touch rollups.
    private static let maxRawBytes = 5 * 1024 * 1024
    private static let maxRawAge: TimeInterval = 90 * 86_400

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Records one event. Fire-and-forget — a metrics failure must never be
    /// able to affect a session, so errors are silently swallowed. Rotation
    /// here is a cheap size check on every call; the more expensive age-based
    /// fold runs separately via `performMaintenance()`.
    static func record(_ event: MetricEvent) {
        guard let line = try? encoder.encode(event) else { return }
        lock.lock(); defer { lock.unlock() }

        if let size = try? FileManager.default.attributesOfItem(atPath: rawURL.path)[.size] as? Int, size > maxRawBytes {
            foldOldestThird()
        }
        appendLine(line, to: rawURL)
    }

    /// Age-based fold: anything past `maxRawAge` gets rolled up and dropped
    /// from the raw log. Call once per app launch (not per-event) — it reads
    /// and decodes the whole raw file, which is fine occasionally but not on
    /// every write.
    static func performMaintenance() {
        lock.lock(); defer { lock.unlock() }
        var events = decodeEvents(try? Data(contentsOf: rawURL))
        guard !events.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-maxRawAge)
        let dropped = events.filter { $0.at < cutoff }
        guard !dropped.isEmpty else { return }
        events.removeAll { $0.at < cutoff }
        appendRollups(for: dropped)
        rewriteRaw(events)
    }

    /// All raw events, optionally filtered to those at/after `since`. Does
    /// NOT include folded/rolled-up history — see `dailyRollups()`.
    static func events(since: Date? = nil) -> [MetricEvent] {
        lock.lock()
        let data = try? Data(contentsOf: rawURL)
        lock.unlock()
        let all = decodeEvents(data)
        guard let since else { return all }
        return all.filter { $0.at >= since }
    }

    /// Compact daily history for events that have aged out of the raw log —
    /// only consulted for the "All time" window.
    static func dailyRollups() -> [MetricDailyRollup] {
        lock.lock()
        let data = try? Data(contentsOf: rollupURL)
        lock.unlock()
        guard let data else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
            try? decoder.decode(MetricDailyRollup.self, from: Data($0.utf8))
        }
    }

    // MARK: Rotation (size-triggered, called with `lock` already held)

    /// Drops the oldest third by volume, folding it into daily rollups first
    /// so it isn't simply discarded.
    private static func foldOldestThird() {
        var events = decodeEvents(try? Data(contentsOf: rawURL))
        guard !events.isEmpty else { return }
        events.sort { $0.at < $1.at }
        let cut = events.count / 3
        guard cut > 0 else { return }
        let dropped = Array(events.prefix(cut))
        events.removeFirst(cut)
        appendRollups(for: dropped)
        rewriteRaw(events)
    }

    private static func appendRollups(for dropped: [MetricEvent]) {
        var buckets: [String: MetricDailyRollup] = [:]
        for event in dropped {
            let day = dayFormatter.string(from: event.at)
            let key = "\(day)|\(event.category)|\(event.type)"
            var bucket = buckets[key] ?? MetricDailyRollup(
                day: day, category: event.category, type: event.type,
                count: 0, durationSumMS: 0, durationSampleCount: 0, durationMaxMS: 0
            )
            bucket.count += 1
            if let ms = event.durationMS {
                bucket.durationSumMS += ms
                bucket.durationSampleCount += 1
                bucket.durationMaxMS = max(bucket.durationMaxMS, ms)
            }
            buckets[key] = bucket
        }
        var out = Data()
        for bucket in buckets.values {
            guard let line = try? encoder.encode(bucket) else { continue }
            out.append(line)
            out.append(Data("\n".utf8))
        }
        appendData(out, to: rollupURL)
    }

    private static func rewriteRaw(_ events: [MetricEvent]) {
        var out = Data()
        for event in events {
            guard let line = try? encoder.encode(event) else { continue }
            out.append(line)
            out.append(Data("\n".utf8))
        }
        try? out.write(to: rawURL, options: .atomic)
    }

    // MARK: Helpers

    private static func decodeEvents(_ data: Data?) -> [MetricEvent] {
        guard let data else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
            try? decoder.decode(MetricEvent.self, from: Data($0.utf8))
        }
    }

    private static func appendLine(_ line: Data, to url: URL) {
        appendData(line + Data("\n".utf8), to: url)
    }

    private static func appendData(_ data: Data, to url: URL) {
        guard let handle = FileHandle(forWritingAtPath: url.path) else {
            try? data.write(to: url)
            return
        }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(data)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f
    }()
}
