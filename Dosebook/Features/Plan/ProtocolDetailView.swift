import SwiftUI
import DosebookCore
import DosebookStore

/// A protocol to read: what it asks for, what it draws from and what has been logged.
/// Changing it is one step further, behind Edit.
struct ProtocolDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var protocolId: String
    var onEdit: (DoseProtocol) -> Void
    @State private var confirmDelete = false

    var body: some View {
        if let p = store.data.mine.protocols.first(where: { $0.id == protocolId }) { content(p) }
    }

    private func content(_ p: DoseProtocol) -> some View {
        let now = nowMillis()
        let data = store.data
        let peptide = data.peptide(p.peptideId)
        let span = phaseSpanAt(p, now)
        let schedule = span?.schedule ?? p.schedule
        let dose = scheduledDoseMcg(p, now)
        let stock = stockFor(data.mine.vials, p.peptideId, dose, now, containerForDose(peptide?.preparation, p.route))
        let logs = data.mine.logs.filter { $0.protocolId == p.id }.sorted { $0.at > $1.at }.prefix(10)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(peptide?.name ?? p.peptideId).font(.title3.weight(.semibold))
                    if let contents = blendContents(peptide) { Text(contents).font(.caption).foregroundStyle(.secondary) }
                    LabeledContent(t("plan_dose"), value: doseLabelPerDay(dose, dosesPerDoseDay(schedule), peptide))
                    DoseMarksText(peptideId: p.peptideId, doseMcg: dose, route: p.route, nowMs: now, protocolId: p.id)
                        .font(.caption).foregroundStyle(.secondary)
                    if doseDaysPerWeek(schedule) > 1 {
                        LabeledContent(t("ios_weekly_dose"), value: doseLabel(weeklyDoseMcg(p, now), peptide))
                    }
                    LabeledContent(t("plan_how_often"), value: describeSchedule(schedule))
                    if p.active, let next = protocolNextDoseTime(p, now) {
                        LabeledContent(t("ios_detail_next"), value: relativeTime(next, nowMs: now))
                    }
                    LabeledContent(t("plan_start_date"), value: formatDate(p.startedAt))
                    if p.active, let run = runProgress(p, now) {
                        Text(runBadgeText(run) + " · " + runLengthLine(run)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let sites = p.sites, !sites.isEmpty {
                        LabeledContent(t("ios_detail_sites"), value: sites.map(siteLabel).joined(separator: ", "))
                    }
                    LabeledContent(t("ios_detail_stock"), value: t("count_doses", ["n": .number(stock.dosesRemaining)]))
                    if let v = data.chosenVial(for: p, now) {
                        LabeledContent(t("ios_stock_section"), value: "\(jsNumberString(v.strengthMg)) mg")
                    }
                }
                .card()

                ProjectionPreviewView(protocol_: p, peptide: peptide, resolve: { data.peptide($0) }).card()

                if !logs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: t("ios_detail_recent"))
                        ForEach(logs) { l in
                            HStack {
                                Text(formatDateTime(l.at, nowMs: now))
                                Spacer()
                                Text(l.isSkipped ? t("ios_day_skipped") : doseLabel(l.doseMcg, peptide)).foregroundStyle(.secondary)
                            }
                            .font(.footnote).monospacedDigit()
                        }
                    }
                    .card()
                }

                HStack {
                    Button { store.mutate { $0.updateProtocol(p.id) { $0.active.toggle() } } } label: {
                        Label(p.active ? t("plan_pause_protocol") : t("plan_resume_protocol"), systemImage: p.active ? "pause" : "play")
                    }
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: { Label(t("plan_delete_named", ["name": .string(p.name)]), systemImage: "trash") }
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: READABLE_WIDTH)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(p.name)
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button(t("ios_detail_edit")) { onEdit(p) } }
        }
        .confirmationDialog(t("plan_delete_named", ["name": .string(p.name)]), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(t("plan_delete_named", ["name": .string(p.name)]), role: .destructive) {
                dismiss()
                store.mutate { $0.removeProtocol(p.id) }
            }
        }
    }
}
