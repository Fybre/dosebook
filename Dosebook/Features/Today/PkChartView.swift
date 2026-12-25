import SwiftUI
import Charts
import DosebookCore

/// Estimated levels for the last fortnight and the coming week. Dashed for a
/// curve not measured in people. Touch to read any moment.
struct PkChartView: View {
    var allSeries: [PkSeries]
    var now: Millis
    var describeVial: (String) -> String? = { _ in nil }
    /// Defaults to the last fortnight and the coming week.
    var range: ClosedRange<Millis>? = nil
    /// Chart and readout only, for a single compound's demonstration curve.
    var compact = false
    @State private var picked: Date?
    /// Compounds switched off from the legend, kept between launches (one id per line).
    @AppStorage("pk.hidden") private var hiddenRaw = ""
    private var hidden: Set<String> { Set(hiddenRaw.split(separator: "\n").map(String.init)) }
    /// The compact demonstration chart has no legend, so it always shows everything.
    private var series: [PkSeries] { compact ? allSeries : allSeries.filter { !hidden.contains($0.id) } }
    private func toggle(_ id: String) {
        var h = hidden
        if h.contains(id) { h.remove(id) } else { h.insert(id) }
        hiddenRaw = h.sorted().joined(separator: "\n")
    }

    private var from: Millis { range?.lowerBound ?? now - 14 * DAY_MS }
    private var to: Millis { range?.upperBound ?? now + 7 * DAY_MS }

    var body: some View {
        // Enough points that a short half-life is not aliased into uneven spikes: at least
        // four per half-life, between 240 and 1500 across the three weeks shown.
        let shortest = series.map(\.params.halfLifeHours).min() ?? 24
        let steps = Int(min(1500, max(240, (to - from) / HOUR_MS / max(0.25, shortest / 4))))
        let samples = series.map { s in (s, levelSeries(from, to, steps, s.doses, s.params, s.referenceMcg)) }
        let at = picked.map(\.millis) ?? now
        VStack(alignment: .leading, spacing: 10) {
            if !compact {
                CardHeader(title: t("now_circulating"))
                FlowLegend(series: allSeries, hidden: hidden, toggle: toggle)
                if series.isEmpty { Text(t("ios_chart_all_hidden")).font(.caption).foregroundStyle(.secondary) }
            }
            Chart {
                ForEach(samples, id: \.0.id) { s, points in
                    ForEach(points, id: \.t) { p in
                        LineMark(x: .value("t", Date(millis: p.t)), y: .value("level", p.level), series: .value("s", s.id))
                            .foregroundStyle(s.tone.color)
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: s.basis.map { $0 == .published ? [] : [5, 4] } ?? []))
                            .interpolationMethod(.monotone)
                    }
                    ForEach(Array(s.doses.filter { $0.at >= from && $0.at <= to }.enumerated()), id: \.offset) { _, d in
                        PointMark(x: .value("t", Date(millis: d.at)), y: .value("level", 0))
                            .symbol(.triangle).symbolSize(30).foregroundStyle(s.tone.color)
                    }
                }
                // One dose's own peak: above it, doses are stacking up.
                RuleMark(y: .value("one dose", 1.0)).foregroundStyle(.secondary.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                RuleMark(x: .value("now", Date(millis: now))).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                if let picked { RuleMark(x: .value("picked", picked)).foregroundStyle(Color.accentColor) }
            }
            .chartXScale(domain: Date(millis: from)...Date(millis: to))
            .chartYAxis { AxisMarks(position: .leading) }
            .chartYAxisLabel(t("ios_chart_axis"), position: .leading)
            .chartXSelection(value: $picked)
            .frame(height: 200).chartWhenActive(height: 200)
            // Thousands of points mean nothing read out one by one: say where each level stands.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("ios_chart_spoken"))
            .accessibilityValue(spoken(at))
            readout(at)
            if !compact { Text(t("now_curve_note")).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func spoken(_ at: Millis) -> String {
        if series.isEmpty { return t("ios_chart_all_hidden") }
        let levels = series.map { s in
            "\(s.label): " + t("now_percent_of_peak", ["pct": .string(jsToFixed(breakdownAt(at, s.doses, s.params, s.referenceMcg).total * 100, 0))])
        }
        return "\(formatDate(at)), \(formatTime(at)). " + levels.joined(separator: ". ")
    }

    @ViewBuilder private func readout(_ at: Millis) -> some View {
        let rows = series.map { ($0, breakdownAt(at, $0.doses, $0.params, $0.referenceMcg)) }
            .filter { $0.1.total > 0.005 }
            .sorted { $0.1.total > $1.1.total }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(formatDate(at)), \(formatTime(at))").font(.caption.bold())
                Text(abs(at - now) < 60_000 ? "now" : at > now ? "projected" : "past").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(t("pk_touch_chart")).font(.caption2).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(t("pk_nothing_circulating")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.0.id) { s, b in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Circle().fill(s.tone.color).frame(width: 7, height: 7)
                        Text(s.label).font(.footnote.weight(.medium))
                        Spacer()
                        Text(t("now_percent_of_peak", ["pct": .string(jsToFixed(b.total * 100, 0))])).font(.footnote.monospacedDigit())
                    }
                    ForEach(Array(b.contributions.enumerated()), id: \.offset) { _, c in
                        Text("  \(formatDose(c.dose.amountMcg)) · \(relativeTime(c.dose.at, nowMs: at)) · \(percent(c.share))"
                             + (c.dose.vialId.flatMap(describeVial).map { " · \($0)" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct FlowLegend: View {
    var series: [PkSeries]
    var hidden: Set<String>
    var toggle: (String) -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private var items: some View {
        ForEach(series) { s in
            let off = hidden.contains(s.id)
            Button { toggle(s.id) } label: {
            HStack(spacing: 4) {
                if s.basis == nil || s.basis == .published { Circle().fill(s.tone.color).frame(width: 8, height: 8) }
                else { Circle().strokeBorder(s.tone.color, lineWidth: 1.5).frame(width: 8, height: 8) }
                Text(s.label)
                if s.basis == .elsewhere { Text(t("now_estimated")).foregroundStyle(.tertiary) }
                if s.basis == .yours { Text(t("now_your_figure")).foregroundStyle(.tertiary) }
            }
            .opacity(off ? 0.4 : 1)
            .strikethrough(off)
            .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(t(off ? "ios_chart_hidden" : "ios_chart_shown"))
            .accessibilityHint(t("ios_chart_toggle_hint"))
        }
    }
}
