import SwiftUI
import DosebookCore
import DosebookStore

/// Today's doses as a checklist: every line the same height, logged from the right, and
/// kept in place once done. Tapping a line shows the detail behind it.
struct DayDosesView: View {
    @Environment(AppStore.self) private var store
    var tracks: [Track]
    var now: Millis
    var showLater: Bool
    var onDetails: (_ peptideId: String, _ anySite: Bool) -> Void
    var onAddVial: (_ peptideId: String) -> Void
    /// The screen's clock only ticks each minute; a log has to show at once.
    var onChanged: () -> Void

    @State private var expanded: Set<String> = []
    @State private var undoing: DayDose?
    @State private var early: DayDose?

    private var rows: [DayDose] {
        dayDoses(tracks.map(\.protocol_), store.data.mine.logs, now)
            .filter { showLater || $0.state != .later }
            // More than an hour ahead is not "due now" yet: shown as later, and logging it early asks first.
            .map { row in
                var row = row
                if row.state == .due, row.at > now + HOUR_MS { row.state = .later }
                return row
            }
    }

    var body: some View {
        let rows = rows
        let groups = store.data.liveProtocolGroups
        let grouped = Set(groups.flatMap(\.protocolIds))
        VStack(alignment: .leading, spacing: 16) {
            ForEach(groups) { g in
                let mine = rows.filter { g.protocolIds.contains($0.protocolId) }
                if !mine.isEmpty { section(g.name, mine, icon: "square.stack") }
            }
            let loose = rows.filter { !grouped.contains($0.protocolId) }
            if !loose.isEmpty { section(t("ios_day_title"), loose, icon: nil) }
        }
        .confirmationDialog(t("ios_day_undo_title"), isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } }), titleVisibility: .visible) {
            Button(t("now_undo"), role: .destructive) {
                if let id = undoing?.log?.id { store.mutate { $0.removeLog(id) }; onChanged() }
                undoing = nil
            }
            Button(t("cancel"), role: .cancel) { undoing = nil }
        }
        // A dose logged hours early is usually a misread line, so it asks.
        .confirmationDialog(t("now_log_ahead_title", ["time": .string(early.map { formatTime($0.at) } ?? "")]),
                            isPresented: Binding(get: { early != nil }, set: { if !$0 { early = nil } }), titleVisibility: .visible) {
            Button(t("now_yes_log_it")) {
                if let row = early, let track = track(row) { log(track, row, site: suggested(track)) }
                early = nil
            }
            Button(t("cancel"), role: .cancel) { early = nil }
        }
    }

    private func track(_ row: DayDose) -> Track? { tracks.first { $0.id == row.protocolId } }

    @ViewBuilder private func section(_ title: String, _ rows: [DayDose], icon: String?) -> some View {
        let done = rows.filter { $0.log != nil }.count
        let owed = rows.filter { $0.state == .due || $0.state == .overdue }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).foregroundStyle(.secondary).accessibilityHidden(true) }
                Text(title).font(.subheadline.weight(.semibold))
                Text(t("ios_day_count", ["n": .number(Double(done)), "total": .number(Double(rows.count))])).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if icon != nil, owed.count > 1 {
                    Button(t("ios_group_log_all", ["n": .number(Double(owed.count))])) {
                        for row in owed { if let track = track(row) { log(track, row, site: nil) } }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            .padding(.bottom, 6)
            ForEach(rows) { row in
                if let track = track(row) {
                    line(row, track)
                    if expanded.contains(row.id) { detail(row, track) }
                    if row.id != rows.last?.id { Divider() }
                }
            }
        }
        .card()
    }

    /// The vial this dose comes out of, filled to what is left; packs and sprays get a symbol.
    @ViewBuilder private func container(_ row: DayDose, _ track: Track) -> some View {
        let data = store.data
        let kind = containerForDose(track.peptide?.preparation, track.protocol_.route)
        if kind == .vial {
            let vial = row.log != nil
                ? data.mine.vials.first { $0.id == row.log?.vialId }
                : data.chosenVial(for: track.protocol_, now) ?? pickVialForDose(data.mine.vials, track.protocol_.peptideId, track.targetMcg, now, kind)
            VialLevel(vial: vial, tone: track.tone.color)
        } else {
            Image(systemName: kind == .pack ? "pills.fill" : "nose").font(.footnote).foregroundStyle(track.tone.color)
                .accessibilityHidden(true)
        }
    }

    private func dose(_ row: DayDose, _ track: Track) -> String {
        let mcg = row.log?.doseMcg ?? track.targetMcg
        return blendTotalLabel(mcg, track.peptide) ?? doseLabel(mcg, track.peptide)
    }

    private func status(_ row: DayDose) -> Text {
        switch row.state {
        case .overdue: Text("\(t("due_overdue")) · \(row.at >= startOfLocalDay(now) ? formatTime(row.at) : relativeTime(row.at, nowMs: now))").foregroundColor(Tone.rose.color)
        case .due: Text("\(t("due_now")) · \(formatTime(row.at))").foregroundColor(Tone.tangerine.color)
        case .later: Text(t("ios_day_later_today", ["time": .string(formatTime(row.at))]))
        case .taken: Text(t("ios_day_taken", ["time": .string(formatTime(row.log?.at ?? row.at))]))
        case .skipped: Text(t("ios_day_skipped"))
        }
    }

    private func line(_ row: DayDose, _ track: Track) -> some View {
        let done = row.log != nil
        let low = stockIsLow(track.stock, supplyDays: track.supplyDays, store.data.settings)
        return HStack(spacing: 10) {
            Button { withAnimation { toggle(row.id) } } label: {
                HStack(spacing: 10) {
                    container(row, track).opacity(done ? 0.4 : 1).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(track.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if low, !done {
                                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Tone.rose.color)
                                    .accessibilityLabel(t("ios_day_low"))
                            }
                            Image(systemName: expanded.contains(row.id) ? "chevron.up" : "chevron.down")
                                .font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        // On its own line, so the time is never cut off by the dose.
                        status(row).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            Text(dose(row, track)).monospacedDigit()
                            if !done {
                                DoseMarksText(peptideId: track.protocol_.peptideId, doseMcg: track.targetMcg, route: track.protocol_.route, nowMs: now, protocolId: track.protocol_.id)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .foregroundStyle(done ? Color.secondary : Color.primary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { act(row, track) } label: {
                Image(systemName: row.state == .taken ? "checkmark" : row.state == .skipped ? "arrow.uturn.right" : "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .foregroundStyle(row.state == .taken ? Tone.leaf.color : row.state == .skipped ? Color.secondary : track.tone.color)
                    .background(row.state == .taken ? Tone.leaf.color.opacity(0.15) : Color.clear, in: Circle())
                    .overlay(Circle().strokeBorder(row.state == .taken ? Color.clear : Color.secondary.opacity(0.35), lineWidth: 1.5))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(done ? "\(t("now_undo")) \(track.name)" : "\(t("ios_now_log_now")) \(track.name)")
        }
        .padding(.vertical, 6)
        .contextMenu {
            if done {
                Button { undoing = row } label: { Label(t("now_undo"), systemImage: "arrow.uturn.backward") }
            } else {
                Button { act(row, track) } label: { Label(t("ios_now_log_now"), systemImage: "plus") }
                let options = choices(track)
                if options.count > 1 {
                    Menu(t("now_site_hint")) {
                        ForEach(options) { c in Button(siteLabel(c.site)) { log(track, row, site: c.site) } }
                    }
                }
                Button { onDetails(track.protocol_.peptideId, false) } label: { Label(t("now_details"), systemImage: "square.and.pencil") }
                Button { skip(track, row) } label: { Label(t("ios_now_skip"), systemImage: "arrow.uturn.right.circle") }
            }
        }
    }

    @ViewBuilder private func detail(_ row: DayDose, _ track: Track) -> some View {
        let low = stockIsLow(track.stock, supplyDays: track.supplyDays, store.data.settings)
        VStack(alignment: .leading, spacing: 8) {
            Text(track.protocol_.name).foregroundStyle(.secondary)
            if let snap = track.snap {
                ProgressView(value: min(1, snap.level)).tint(track.tone.color)
                Text(t("now_percent_of_peak", ["pct": .string(jsToFixed(snap.percentOfPeak, 0))])).fontWeight(.semibold).monospacedDigit()
            }
            if let phase = track.phase { Text(phase.label).foregroundStyle(track.tone.color) }
            if !track.blendParts.isEmpty, let peptide = track.peptide {
                BlendBreakdownView(blend: peptide, doseMcg: track.targetMcg, resolve: { store.data.peptide($0) }, dosesPerWeek: protocolDosesPerWeek(track.protocol_, now))
            }
            if row.log == nil, let site = suggested(track) { Label(siteLabel(site), systemImage: "mappin") }
            if let site = row.log?.site, routeHasSite(track.protocol_.route) { Text(siteLabel(site)) }
            Text("\(t("now_stock_label")) \(t("count_doses", ["n": .number(track.stock.dosesRemaining)]))")
                .foregroundStyle(low ? Tone.rose.color : Color.secondary)
            if track.peptide?.preparation != .tablet, track.stock.openCount > 0, track.stock.dosesInOpenVials == 0, track.stock.sealedCount > 0 {
                Text(t("ios_open_vial_short")).foregroundStyle(Tone.tangerine.color)
            }
            Text(t("now_last_dose") + " " + (track.lastLoggedAt.map { relativeTime($0, nowMs: now) } ?? t("now_never"))).foregroundStyle(.secondary)
            HStack {
                if row.log == nil {
                    Button(t("now_details")) { onDetails(track.protocol_.peptideId, false) }
                    Button(t("ios_now_skip")) { skip(track, row) }
                }
                if low {
                    Button(t(track.peptide?.preparation == .tablet ? "ios_now_add_pack" : "stock_add_vial")) { onAddVial(track.protocol_.peptideId) }
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 30).padding(.bottom, 10)
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func act(_ row: DayDose, _ track: Track) {
        if row.log != nil { undoing = row }
        else if row.state == .later { early = row }
        else { log(track, row, site: suggested(track)) }
    }

    private func choices(_ track: Track) -> [SiteUsage] {
        routeHasSite(track.protocol_.route)
            ? siteChoices(store.data.mine.logs.filter { $0.peptideId == track.protocol_.peptideId }, now, allowed: store.data.allowedSites(for: track.protocol_))
            : []
    }

    private func suggested(_ track: Track) -> InjectionSite? { choices(track).first?.site }

    private func log(_ track: Track, _ row: DayDose, site: InjectionSite?) {
        let p = track.protocol_
        var entry = DoseLog(id: "", profileId: "", protocolId: p.id, peptideId: p.peptideId, at: nowMillis(), doseMcg: track.targetMcg,
                            route: p.route, site: routeHasSite(p.route) ? site : nil)
        entry.slotAt = row.at
        store.mutate { _ = $0.addLog(entry) }
        onChanged()
    }

    /// A skipped dose is a record, not a gap. Dated at its slot, so it answers that one.
    private func skip(_ track: Track, _ row: DayDose) {
        let p = track.protocol_
        var entry = DoseLog(id: "", profileId: "", protocolId: p.id, peptideId: p.peptideId, at: row.at,
                            doseMcg: track.targetMcg, route: p.route, skipped: true)
        entry.slotAt = row.at
        store.mutate { _ = $0.addLog(entry) }
        onChanged()
    }
}
