import SwiftUI

/// Token usage across all sessions — which ones are actually burning the
/// subscription. Ranked by cost-weighted tokens, not raw tokens: cache reads cost
/// ~10% and output ~5×, so a session re-reading a big cached context racks up
/// billions of raw tokens while being cheap.
struct UsageScreen: View {
    @ObservedObject var client: NexusClient
    @State private var refreshing = false

    var body: some View {
        Group {
            if let usage = client.usage {
                List {
                    Section {
                        totalCard(usage.total)
                    }
                    if usage.sessions.isEmpty {
                        Section {
                            Text("No usage recorded yet.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Section("By session · cost-weighted") {
                            ForEach(usage.sessions) { entry in
                                row(entry, max: usage.sessions.first?.weighted ?? 1)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Reading transcripts…").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Usage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                client.requestUsage()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
        }
        .onAppear { client.requestUsage() }
        .refreshable { client.requestUsage() }
    }

    private func totalCard(_ t: UsageEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ALL SESSIONS")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(t.weighted.compactTokens)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text("cost-weighted tokens")
                .font(.caption).foregroundStyle(.secondary)
            Text("\(t.total.compactTokens) raw — cache reads cost ~10% and output ~5×, so this weights them.")
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            stat("Output", t.output, tint: .orange, note: "the expensive half — what the model wrote")
            stat("Fresh input", t.freshInput, tint: .blue, note: "read at full price")
            stat("From cache", t.cacheRead, tint: .green, note: "~10% price — higher is better")

            if t.freshInput + t.cacheRead > 0 {
                HStack {
                    Text("CACHE HIT")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.0f%%", t.cacheHit * 100))
                        .font(.subheadline.weight(.bold)).monospacedDigit()
                        .foregroundStyle(t.cacheHit > 0.7 ? .green : .orange)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func stat(_ label: String, _ value: Int, tint: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label).font(.subheadline)
                Spacer()
                Text(value.compactTokens)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(tint)
            }
            Text(note).font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func row(_ e: UsageEntry, max maxWeighted: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: e.agent == "codex" ? "chevron.left.slash.chevron.right" : "sparkle")
                    .font(.caption2)
                    .foregroundStyle(e.agent == "codex" ? .purple : .blue)
                Text(e.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Text(e.weighted.compactTokens)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let frac = maxWeighted > 0 ? CGFloat(e.weighted) / CGFloat(maxWeighted) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(e.agent == "codex" ? Color.purple : Color.blue)
                        .frame(width: Swift.max(3, geo.size.width * frac))
                }
            }
            .frame(height: 4)

            HStack(spacing: 6) {
                ForEach(e.models, id: \.self) { m in
                    Text(m)
                        .font(.caption2).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                Text("out \(e.output.compactTokens)")
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
        .padding(.vertical, 4)
    }
}
