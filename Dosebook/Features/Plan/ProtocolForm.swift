import SwiftUI
import DosebookCore
import DosebookStore

/// Create a protocol, or edit one. Fields the form does not ask about
/// (`active`, `endedAt`, `notes`) are carried through untouched.
struct ProtocolForm: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var initial: DoseProtocol?
    /// For a new protocol: the compound to start with, as when a vial was scanned.
    var startingPeptideId: String? = nil
    /// For a new protocol: the dose to start at, as worked out in the calculator.
    var startingDoseMcg: Double? = nil

    enum PlanMode: String { case fixed, titration, phases }
    static let existingTitration = "__existing__"

    @State private var peptideId = ""
    @State private var name = ""
    @State private var doseMcg: Double = 500
    @State private var kind: ScheduleKind = .intervalDays
    @State private var intervalDays: Double = 7
    @State private var daysOfWeek: [Int] = [1]
    @State private var times: [String] = ["09:00"]
    @State private var startedAt: Date = Date()
    @State private var cycleOn: Double = 0
    @State private var cycleOff: Double = 0
    @State private var sites: [InjectionSite] = []
    @State private var planMode: PlanMode = .fixed
    @State private var phases: [ProtocolPhase] = []
    @State private var doseUnit: DoseUnit = .mcg
    @State private var titrationId = ""
    @State private var route: Route = .subcutaneous
    /// The stock item to draw from; empty lets the app choose.
    @State private var stockVialId = ""
    @State private var loaded = false
    @State private var addingCompound = false
    @State private var askVial = false
    /// Set when the edit moved a dose onto today at a time that has already passed.
    @State private var movedToday: Millis?
    @State private var addingVial: VialFor?
    @State private var stockBefore: Set<String> = []
    /// Entering the week's total instead of one day's dose. The day's dose follows from it
    /// and from the days chosen, so changing the days keeps the week the same.
    @State private var weeklyMode = false
    @State private var weeklyMcg: Double = 0

    private var peptides: [Peptide] { store.data.allPeptides }
    private var peptide: Peptide? { store.data.peptide(peptideId) }
    private var titration: TitrationPlan? { peptide?.titrations?.first { $0.id == titrationId } }
    private var keepingExisting: Bool { planMode == .titration && titrationId == Self.existingTitration && !(initial?.titration ?? []).isEmpty }
    private var titrationSteps: [TitrationStep]? {
        guard planMode == .titration else { return nil }
        return titration?.steps ?? (keepingExisting ? initial?.titration : nil)
    }
    private var titrationAutoAdvance: Bool { titration != nil ? true : (keepingExisting ? initial?.titrationAutoAdvance ?? false : false) }
    private var lockedDose: Double? { planMode == .phases ? phases.first?.doseMcg : titrationSteps?.first?.doseMcg }
    private var doseDays: Double { doseDaysPerWeek(schedule) }
    /// Weekly entry only makes sense for a plain fixed dose on a schedule with set days.
    private var canEnterWeekly: Bool { planMode == .fixed && lockedDose == nil && doseDays > 0 }
    private var weekly: Bool { weeklyMode && canEnterWeekly }
    private var weeklyBinding: Binding<Double> {
        Binding(get: { weeklyMcg }, set: { weeklyMcg = $0; doseMcg = jsFixed(dailyDoseMcg(forWeekly: $0, schedule), 6) })
    }
    private var weeklyEntryChoice: Binding<Bool> {
        Binding(get: { weekly }, set: { on in
            weeklyMode = on
            if on { weeklyMcg = jsFixed(doseMcg * doseDays, 6) }
        })
    }
    private var isTablet: Bool { peptide?.preparation == .tablet }
    private var routes: [Route] { routeChoices(peptide?.routes ?? [], store.data.mine.vials, peptideId, peptide?.preparation) }

    private var stockChoices: [Vial] {
        drawableVials(store.data.mine.vials, peptideId, nowMillis(), containerForDose(peptide?.preparation, route))
    }

    private func stockLabel(_ v: Vial) -> String {
        let st = vialStatus(v)
        let left = isPack(v) ? t("count_tablets", ["n": .number(tabletsRemaining(v))])
            : v.state == .reconstituted && v.diluentMl != nil ? t("log_ml_left", ["ml": .string(trim(st.remainingMl, 2))]) : t("stock_sealed")
        return "\(jsNumberString(v.strengthMg)) mg · \(left)\(st.expired ? " · " + t("stock_past_date") : "")"
    }

    private var schedule: Schedule {
        let clean = Array(Set(times.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
        return Schedule(kind: kind,
                        intervalDays: kind == .intervalDays ? intervalDays : nil,
                        daysOfWeek: kind == .daysOfWeek ? daysOfWeek : nil,
                        timeOfDay: kind == .asNeeded ? nil : (clean.first ?? "09:00"),
                        timesOfDay: kind == .asNeeded || clean.count < 2 ? nil : clean,
                        cycleWeeksOn: cycleOn > 0 ? cycleOn : nil,
                        cycleWeeksOff: cycleOff > 0 ? cycleOff : nil)
    }

    private func sameSchedule(_ a: Schedule, _ b: Schedule) -> Bool {
        a.kind == b.kind && a.intervalDays == b.intervalDays && scheduleTimes(a) == scheduleTimes(b)
            && a.cycleWeeksOn == b.cycleWeeksOn && a.cycleWeeksOff == b.cycleWeeksOff && (a.daysOfWeek ?? []) == (b.daysOfWeek ?? [])
    }

    private func samePhases(_ a: [ProtocolPhase]?, _ b: [ProtocolPhase]?) -> Bool {
        let x = a ?? [], y = b ?? []
        guard x.count == y.count else { return false }
        return zip(x, y).allSatisfy { p, q in
            guard p.doseMcg == q.doseMcg, p.weeks == q.weeks else { return false }
            switch (p.schedule, q.schedule) {
            case (nil, nil): return true
            case let (s?, r?): return sameSchedule(s, r)
            default: return false
            }
        }
    }

    /// The one edit that reaches backwards: adherence replays the schedule over past dates.
    private var rewritesHistory: Bool {
        guard let initial else { return false }
        return !sameSchedule(schedule, initial.schedule) || startedAt.millis != initial.startedAt
            || !samePhases(planMode == .phases ? phases : nil, initial.phases)
    }

    private var draft: DoseProtocol {
        DoseProtocol(id: initial?.id ?? "draft", profileId: initial?.profileId ?? "draft", peptideId: peptideId,
                     name: name.isEmpty ? "draft" : name, active: initial?.active ?? true, startedAt: startedAt.millis,
                     doseMcg: lockedDose ?? doseMcg, route: route, schedule: schedule, titration: titrationSteps,
                     titrationAutoAdvance: titrationAutoAdvance, phases: planMode == .phases ? phases : nil)
    }

    var body: some View {
        Form {
            Section(t("plan_peptide")) {
                Picker(t("plan_peptide"), selection: Binding(get: { peptideId }, set: pick)) {
                    ForEach(peptides) { Text($0.name).tag($0.id) }
                }
                Button { addingCompound = true } label: { Label(t("add_compound_inline"), systemImage: "plus") }
                BlendAmountsPrompt(peptideId: peptideId)
                if routes.count > 1 {
                    Picker(t("plan_route"), selection: $route) { ForEach(routes, id: \.self) { Text($0.label).tag($0) } }
                    Text(route == .intranasal ? t("plan_route_hint_nasal") : t("plan_route_hint")).font(.caption).foregroundStyle(.secondary)
                }
            }

            if !peptideId.isEmpty {
                Section {
                    Picker(t("ios_stock_section"), selection: Binding(get: { stockChoices.contains { $0.id == stockVialId } ? stockVialId : "" }, set: { stockVialId = $0 })) {
                        Text(t("ios_stock_auto")).tag("")
                        ForEach(stockChoices) { Text(stockLabel($0)).tag($0.id) }
                    }
                    if let v = stockChoices.first(where: { $0.id == stockVialId }),
                       let text = drawAmountText(from: v, doseMcg: lockedDose ?? doseMcg, scale: (syringeById(store.data.settings.defaultSyringeId) ?? SYRINGES[2]).scale) {
                        LabeledContent(t("ios_stock_dose_is"), value: text).monospacedDigit()
                    } else if stockVialId.isEmpty == false {
                        Text(t("ios_stock_not_ready")).font(.caption).foregroundStyle(.secondary)
                    }
                    if stockChoices.isEmpty { Text(t(isTablet ? "ios_nopack_title" : "ios_novial_title", ["name": .string(peptide?.name ?? peptideId)])).font(.caption).foregroundStyle(Tone.tangerine.color) }
                    Button { stockBefore = Set(store.data.mine.vials.map(\.id)); askVial = true } label: { Label(t("ios_stock_add"), systemImage: "plus") }
                } header: { Text(t("ios_stock_section")) } footer: { Text(t("ios_stock_hint")) }
            }

            Section {
                Picker(t("plan_dose_plan"), selection: $planMode) {
                    Text(t("plan_fixed_short")).tag(PlanMode.fixed)
                    Text(t("plan_titration_short")).tag(PlanMode.titration)
                    Text(t("plan_by_weeks")).tag(PlanMode.phases)
                }
                .pickerStyle(.segmented)
                if planMode == .titration {
                    if !(peptide?.titrations ?? []).isEmpty || keepingExisting {
                        Picker(t("plan_titration_plan"), selection: $titrationId) {
                            Text(t("plan_no_titration")).tag("")
                            if !(initial?.titration ?? []).isEmpty {
                                Text(t("plan_keep_existing", ["n": .number(Double(initial!.titration!.count))])).tag(Self.existingTitration)
                            }
                            ForEach(peptide?.titrations ?? []) { Text($0.name).tag($0.id) }
                        }
                        if let note = titration?.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Text(t("plan_no_published_titration", ["name": .string(peptide?.name ?? t("plan_this_compound"))])).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                FooterRow {
                Text(t(planMode == .phases ? "plan_mode_hint_phases" : planMode == .titration ? "plan_mode_hint_titration" : "plan_mode_hint_fixed"))
            }
            } header: { Text(t("plan_how_dose_decided")) } footer: { FooterWrap {
                Text(t(planMode == .phases ? "plan_mode_hint_phases" : planMode == .titration ? "plan_mode_hint_titration" : "plan_mode_hint_fixed"))
            }}

            if planMode == .phases {
                Section(t("plan_week_by_week")) {
                    PhaseEditorView(phases: $phases, unit: $doseUnit, protocolSchedule: schedule)
                }
            }

            Section {
                if planMode != .phases {
                    if let locked = lockedDose {
                        LabeledContent(t("plan_starting_dose"), value: doseLabel(locked, store.data.peptide(peptideId)))
                        Text(t("plan_dose_set_by_plan", ["dose": .string(doseLabel(locked, store.data.peptide(peptideId)))])).font(.caption).foregroundStyle(.secondary)
                    } else {
                        if canEnterWeekly {
                            Picker(t("ios_weekly_enter_as"), selection: weeklyEntryChoice) {
                                Text(t("ios_weekly_each_day")).tag(false)
                                Text(t("ios_weekly_per_week")).tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        if weekly {
                            DoseRow(label: t("ios_weekly_dose"), value: weeklyBinding, peptide: store.data.peptide(peptideId), range: 0...70_000_000)
                            LabeledContent(t("ios_weekly_each_day_is", ["n": .string(trim(doseDays, 2))]), value: doseLabel(doseMcg, store.data.peptide(peptideId)))
                                .monospacedDigit()
                            Text(t("ios_weekly_hint")).font(.caption).foregroundStyle(.secondary)
                        } else {
                            DoseRow(label: t("plan_dose"), value: $doseMcg, peptide: store.data.peptide(peptideId), range: 0...10_000_000)
                        }
                        if let r = peptide?.doseRanges.first {
                            Text(t("plan_dose_typical", ["low": .string(formatDose(r.lowMcg)), "high": .string(formatDose(r.highMcg))])).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                DatePicker(t("plan_start_date"), selection: $startedAt, displayedComponents: .date)
            }

            Section {
                Picker(t("plan_schedule_type"), selection: $kind) {
                    Text(t("plan_daily")).tag(ScheduleKind.daily)
                    Text(t("plan_every_n_days_short")).tag(ScheduleKind.intervalDays)
                    Text(t("plan_set_days")).tag(ScheduleKind.daysOfWeek)
                    Text(t("plan_as_needed")).tag(ScheduleKind.asNeeded)
                }
                .pickerStyle(.segmented)
                if kind == .intervalDays { NumberRow(label: t("plan_interval"), value: $intervalDays, suffix: t("days"), range: 1...90) }
                if kind == .daysOfWeek { WeekdayPicker(days: $daysOfWeek) }
                if kind != .asNeeded {
                    TimesOfDayEditor(times: $times, dailyMcg: lockedDose == nil ? doseMcg : nil, peptide: store.data.peptide(peptideId))
                    NumberRow(label: t("plan_weeks_on"), value: $cycleOn, range: 0...52)
                    NumberRow(label: t("plan_weeks_off"), value: $cycleOff, range: 0...52)
                    Text(t("ios_plan_weeks_on_hint")).font(.caption).foregroundStyle(.secondary)
                }
                FooterRow { if planMode == .phases { Text(t("plan_how_often_hint")) } }
            } header: { Text(t("plan_how_often")) } footer: { FooterWrap { if planMode == .phases { Text(t("plan_how_often_hint")) } }}

            // Right under the schedule, so changing it shows what it does to the curve.
            Section { ProjectionPreviewView(protocol_: draft, peptide: peptide, resolve: { store.data.peptide($0) }) }

            if routeHasSite(route) {
                Section {
                    SiteMapView(logs: [], selected: Set(sites), disabled: Set(store.data.settings.neverInjectSites), multi: true, onSelect: toggleSite).frame(maxWidth: .infinity)
                    if !sites.isEmpty { Button(t("plan_clear_sites"), role: .destructive) { sites = [] } }
                    FooterRow {
                    Text(sites.isEmpty ? t("plan_sites_hint_empty") : t("plan_sites_pinned", ["n": .number(Double(sites.count))]))
                }
                } header: { Text(t("plan_sites_label")) } footer: { FooterWrap {
                    Text(sites.isEmpty ? t("plan_sites_hint_empty") : t("plan_sites_pinned", ["n": .number(Double(sites.count))]))
                }}
            }

            Section {
                TextField(peptide.map { t("plan_name_example", ["name": .string($0.name)]) } ?? t("plan_name_empty"), text: $name)
                FooterRow { Text(t("plan_name_hint")) }
            } header: { Text(t("plan_name_it")) } footer: { FooterWrap { Text(t("plan_name_hint")) }}

            if rewritesHistory {
                Section {
                    Text(t("plan_rewrite_title")).bold() + Text(" " + t("plan_rewrite_body"))
                }
                .font(.footnote)
            }
        }
        .navigationTitle(initial == nil ? t("plan_new_protocol_form") : t("plan_edit_protocol"))
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(t("cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(initial == nil ? t("plan_create_protocol") : t("plan_save_changes"), action: trySave).disabled(peptideId.isEmpty)
            }
        }
        .sheet(isPresented: $addingCompound) {
            NavigationStack { CustomCompoundForm(onCreated: { pick($0.id) }) }
        }
        // A new protocol with nothing in Stock to draw from: offer the vial now.
        .confirmationDialog(t(isTablet ? "ios_nopack_title" : "ios_novial_title", ["name": .string(peptide?.name ?? peptideId)]), isPresented: $askVial, titleVisibility: .visible) {
            Button(t(isTablet ? "ios_nopack_add" : "ios_novial_sealed")) { addingVial = VialFor(peptideId: peptideId) }
            if routeHasSite(route) && !isTablet { Button(t("ios_novial_mixed")) { addingVial = VialFor(peptideId: peptideId, mixed: true) } }
            Button(t("cancel"), role: .cancel) { }
        } message: { Text(t(isTablet ? "ios_nopack_message" : "ios_novial_message")) }
        // The edit put a dose earlier today that nothing is logged against: ask what it means.
        .confirmationDialog(t("ios_moved_title", ["time": .string(movedToday.map(formatTime) ?? "")]), isPresented: Binding(get: { movedToday != nil }, set: { if !$0 { movedToday = nil } }), titleVisibility: .visible) {
            Button(t("ios_moved_due")) { save(changedAt: startOfLocalDay(nowMillis())) }
            Button(t("ios_moved_next")) { save(changedAt: nowMillis()) }
            Button(t("cancel"), role: .cancel) { }
        } message: { Text(t("ios_moved_message")) }
        .sheet(item: $addingVial, onDismiss: pickNewStock) { v in
            NavigationStack { AddVialForm(startingPeptideId: v.peptideId, alreadyMixed: v.mixed) }
        }
        .onAppear(perform: load)
        // Changing the days keeps the week's total and works out the day's dose again.
        .onChange(of: doseDays) { _, days in
            if weekly, weeklyMcg > 0, days > 0 { doseMcg = jsFixed(weeklyMcg / days, 6) }
        }
        .onChange(of: routes) { _, r in if !r.contains(route) { route = r.first ?? .subcutaneous } }
    }

    /// Back from adding stock: choose what was just added, if it can supply this protocol.
    private func pickNewStock() {
        let fresh = store.data.mine.vials.filter { !stockBefore.contains($0.id) }
        if let v = fresh.first(where: { stockChoices.contains($0) }) { stockVialId = v.id }
    }

    private func toggleSite(_ s: InjectionSite) {
        sites = sites.contains(s) ? sites.filter { $0 != s } : sites + [s]
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let p = initial else {
            if let id = startingPeptideId ?? peptides.first?.id { pick(id) }
            if let dose = startingDoseMcg, dose > 0 { doseMcg = dose }
            phases = [ProtocolPhase(step: 1, doseMcg: startingDoseMcg ?? 500, weeks: 4)]
            return
        }
        peptideId = p.peptideId; name = p.name; doseMcg = p.doseMcg; kind = p.schedule.kind
        intervalDays = p.schedule.intervalDays ?? 7; daysOfWeek = p.schedule.daysOfWeek ?? [1]
        times = scheduleTimes(p.schedule); startedAt = Date(millis: p.startedAt)
        cycleOn = p.schedule.cycleWeeksOn ?? 0; cycleOff = p.schedule.cycleWeeksOff ?? 0
        sites = p.sites ?? []; route = p.route; stockVialId = p.stockVialId ?? ""
        // A saved weekly total still holds only while it matches the day's dose and days.
        let days = doseDaysPerWeek(p.schedule)
        if let target = p.weeklyTargetMcg, days > 0, abs(target - p.doseMcg * days) <= target * 1e-6 {
            weeklyMode = true; weeklyMcg = target
        }
        planMode = !(p.phases ?? []).isEmpty ? .phases : !(p.titration ?? []).isEmpty ? .titration : .fixed
        phases = p.phases ?? [ProtocolPhase(step: 1, doseMcg: p.doseMcg, weeks: 4)]
        doseUnit = phases.contains { $0.doseMcg >= 1000 } ? .mg : .mcg
        if let steps = p.titration, !steps.isEmpty {
            titrationId = store.data.peptide(p.peptideId)?.titrations?.first { $0.steps == steps }?.id ?? Self.existingTitration
        }
    }

    /// A new compound brings its typical dose and frequency with it.
    private func pick(_ id: String) {
        peptideId = id
        stockVialId = ""
        titrationId = ""
        guard let range = store.data.peptide(id)?.doseRanges.first else { return }
        doseMcg = jsRound((range.lowMcg + range.highMcg) / 2)
        if range.perWeek >= 7 { kind = .daily }
        else if range.perWeek > 0 { kind = .intervalDays; intervalDays = max(1, jsRound(7 / range.perWeek)) }
    }

    /// Steps 1, 2, 3 on the way out, and each band's times tidied.
    private func renumbered(_ phases: [ProtocolPhase]) -> [ProtocolPhase] {
        phases.enumerated().map { i, p in
            var out = p
            out.step = i + 1
            if let ts = p.schedule?.timesOfDay {
                let clean = Array(Set(ts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
                out.schedule?.timeOfDay = clean.first ?? p.schedule?.timeOfDay ?? "09:00"
                out.schedule?.timesOfDay = clean.isEmpty ? nil : clean
            }
            return out
        }
    }

    /// Saves, unless the edit moved a dose onto today at a time already gone: then it asks first.
    private func trySave() {
        if let initial, rewritesHistory {
            let logs = logsForProtocol(initial, store.data.logs)
            if let slot = slotsMovedIntoToday(from: initial, to: draft, logs, nowMillis()).first { movedToday = slot; return }
        }
        save(changedAt: nowMillis())
    }

    /// `changedAt` is where the past stops counting when the timing moved: a slot before it is not called missed.
    private func save(changedAt: Millis) {
        var p = initial ?? DoseProtocol(id: "", profileId: "", peptideId: peptideId, name: "", startedAt: 0, doseMcg: 0, route: route, schedule: schedule)
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        p.peptideId = peptideId
        p.name = trimmed.isEmpty ? t("plan_name_example", ["name": .string(peptide?.name ?? t("plan_new_short"))]) : trimmed
        p.startedAt = startedAt.millis
        p.doseMcg = lockedDose ?? doseMcg
        p.weeklyTargetMcg = weekly ? weeklyMcg : nil
        p.route = route
        p.schedule = schedule
        // Stamped only when the timing moved, so a rename does not make the past unknowable.
        p.scheduleChangedAt = rewritesHistory ? changedAt : initial?.scheduleChangedAt
        p.titration = titrationSteps
        p.titrationAutoAdvance = titrationAutoAdvance
        p.phases = planMode == .phases ? renumbered(phases) : nil
        p.sites = sites.isEmpty ? nil : sites
        p.stockVialId = stockChoices.contains { $0.id == stockVialId } ? stockVialId : nil
        if let initial {
            store.mutate { $0.updateProtocol(initial.id) { $0 = p } }
        } else {
            store.mutate { $0.addProtocol(p) }
        }
        dismiss()
    }
}
