import SwiftUI
import DosebookCore
import DosebookStore

/// What is in the fridge, what is on its way, and the water beside it.
struct StockView: View {
    @Environment(AppStore.self) private var store
    @State private var sheet: StockSheet?
    @State private var deleting: Vial?
    /// The compound whose whole stock is about to be deleted.
    @State private var deletingAll: String?
    @State private var finishing: Vial?
    @State private var now = nowMillis()
    @State private var search = ""
    @State private var showAllRunningOut = false
    private static let runningOutShown = 3
    @State private var typeFilter: StockTypeFilter = .all
    /// The Mac can show the shelf as a table instead of rows.
    @AppStorage("bench.stock.table") private var tableOn = false
    private var tableMode: Bool {
        #if os(macOS)
        tableOn
        #else
        false
        #endif
    }

    /// Which kind of stock to show: powder vials, ready liquids and oils, or tablets and packs.
    enum StockTypeFilter: Hashable {
        case all, vials, liquids, packs
        func includes(_ v: Vial) -> Bool {
            switch self {
            case .all: true
            case .packs: isPack(v)
            case .liquids: isLiquid(v) && !isPack(v)
            case .vials: !isPack(v) && !isLiquid(v)
            }
        }
    }

    enum StockSheet: Identifiable {
        case add, scan, history(Vial), edit(Vial), left(Vial), reconstitute(Vial), topUp(Vial), transfer(Vial), tabletSize([Vial]), editAll([Vial]), addBottle, useBottle(DiluentBottle)
        var id: String {
            switch self {
            case .add: "add"
            case .scan: "scan"
            case .edit(let v): "edit" + v.id
            case .history(let v): "h" + v.id
            case .left(let v): "l" + v.id
            case .reconstitute(let v): "r" + v.id
            case .topUp(let v): "t" + v.id
            case .transfer(let v): "s" + v.id
            case .tabletSize(let vs): "z" + vs[0].id
            case .editAll(let vs): "ea" + vs[0].id
            case .addBottle: "bottle"
            case .useBottle(let b): "u" + b.id
            }
        }
    }

    var body: some View {
        let data = store.data
        let mine = data.mine
        let settings = data.settings
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = mine.vials.filter { v in
            typeFilter.includes(v) && (query.isEmpty || [data.peptide(v.peptideId)?.name ?? v.peptideId, v.supplier ?? "", v.lot ?? ""]
                .contains { $0.localizedStandardContains(query) })
        }
        let vials = sortedStockVials(matching, by: settings.stockSort) { data.peptide($0)?.name ?? $0 }
        let currency = settings.currency
        // Paid for and not here: kept out of every stock figure, counted in Spent.
        let onOrder = vials.filter { $0.state == .onOrder }
        let sealed = vials.filter { $0.state == .sealed }
        let open = vials.filter { $0.state == .reconstituted }
        let done = vials.filter { $0.state == .finished || $0.state == .discarded }
        let spend = totalSpend(vials, fallbackCurrency: currency, orders: mine.orders)
        let unused = sumByCurrency(sealed + open, remainingValue, fallbackCurrency: currency)
        let ctx = RowContext(data: data, now: now)

        Group {
        if tableMode {
            #if os(macOS)
            StockTableView(vials: vials, ctx: ctx, onHistory: { sheet = .history($0) }, onEdit: { sheet = .edit($0) }, onDelete: { deleting = $0 })
            #endif
        } else {
        ScrollViewReader { proxy in
        GroupedList {
            if !vials.isEmpty {
                runningOut(sealed + open, ctx: ctx)
                Section {
                    Text(t("ios_stock_counts", ["open": .number(Double(open.count)), "sealed": .number(Double(sealed.count))]))
                        .font(.subheadline)
                    // One figure to a line, so large text never breaks a number in half.
                    if spend.pricedVials > 0 {
                        LabeledContent(t("stock_spent"), value: formatTotals(spend.byCurrency))
                        LabeledContent(t("stock_still_in_vials"), value: formatTotals(unused))
                        if !spend.shippingByCurrency.isEmpty {
                            LabeledContent(t("stock_shipping"), value: formatTotals(spend.shippingByCurrency))
                        }
                        Text(t("stock_priced_vials", ["n": .number(Double(spend.pricedVials))])
                             + (spend.unpricedVials > 0 ? t("stock_without_price", ["n": .number(Double(spend.unpricedVials))]) : "")
                             + "." + (spend.mixed ? t("stock_mixed_currency") : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if query.isEmpty && settings.waterAtBottom != true { waterShelf(mine, settings) }

            if vials.isEmpty && (!query.isEmpty || typeFilter != .all) {
                if query.isEmpty { ContentUnavailableView(t("stock_no_vials"), systemImage: "line.3.horizontal.decrease.circle") }
                else { ContentUnavailableView.search(text: query) }
            } else if vials.isEmpty {
                ContentUnavailableView {
                    Label(t("stock_no_vials"), systemImage: "testtube.2")
                } description: { Text(t("stock_empty_desc")) } actions: {
                    Button(t("ios_stock_add")) { sheet = .add }.buttonStyle(.borderedProminent)
                }
            }

            if !onOrder.isEmpty {
                Section(t("stock_on_order")) {
                    ForEach(groupOnOrder(vials)) { g in
                        VialRow(vial: g.vials[0], group: g, ctx: ctx, actions: [
                            .init(t("stock_it_arrived"), "shippingbox", prominent: true) {
                                // The whole delivery: arriving happened once. Dated from today.
                                let at = nowMillis()
                                store.mutate { d in for v in g.vials { d.updateVial(v.id) { $0.state = .sealed; $0.acquiredAt = at } } }
                            },
                        ], onEdit: { sheet = .edit(g.vials[0]) }, onDelete: { deleting = g.vials[0] }, onDeleteAll: { deletingAll = g.vials[0].peptideId }, onHistory: { sheet = .history(g.vials[0]) })
                    }
                }
            }

            if !open.isEmpty {
                Section {
                    ForEach(open) { v in
                        var actions: [VialAction] = []
                        if !isPack(v) { actions.append(.init(t("stock_add_diluent"), "drop") { sheet = .topUp(v) }) }
                        if !isSpray(v) && !isPack(v) { actions.append(.init(t("stock_to_spray"), "humidifier") { sheet = .transfer(v) }) }
                        if isPack(v) || data.peptide(v.peptideId)?.preparation == .tablet {
                            actions.append(.init(t("stock_set_tablet_size"), nil) { sheet = .tabletSize([v]) })
                        }
                        actions.append(.init(t("stock_mark_empty"), nil) { finishing = v })
                        return VialRow(vial: v, group: nil, ctx: ctx, actions: actions, onEdit: { sheet = .edit(v) }, onDelete: { deleting = v }, onDeleteAll: { deletingAll = v.peptideId }, onHistory: { sheet = .history(v) })
                    }
                } header: { Text(t("stock_open")).id("open") }
            }

            if !sealed.isEmpty {
                // Off unless asked for, so nobody's shelf rearranges itself after an update.
                let rows: [(Vial, VialGroup?)] = settings.groupIdenticalVials == true
                    ? groupSealedVials(sealed).map { ($0.vials[0], $0) } : sealed.map { ($0, nil) }
                Section {
                    ForEach(rows, id: \.0.id) { v, g in
                        var actions: [VialAction] = []
                        if isLiquid(v) {
                            actions.append(.init(t("stock_open_vial"), nil, prominent: true) { store.mutate { $0.updateVial(v.id) { $0 = openPack($0, nowMillis()) } } })
                        } else if isPack(v) {
                            actions.append(.init(t("stock_open_pack"), nil, prominent: true) { store.mutate { $0.updateVial(v.id) { $0 = openPack($0, nowMillis()) } } })
                        } else {
                            actions.append(.init((g?.count ?? 1) > 1 ? t("stock_reconstitute_one") : t("stock_reconstitute"), "drop.fill") { sheet = .reconstitute(v) })
                        }
                        if isPack(v) || data.peptide(v.peptideId)?.preparation == .tablet {
                            actions.append(.init(t("stock_set_tablet_size"), nil) { sheet = .tabletSize(g?.vials ?? [v]) })
                        }
                        return VialRow(vial: v, group: g, ctx: ctx, actions: actions, onEdit: { sheet = .edit(v) }, onEditAll: g.map { g in { sheet = .editAll(g.vials) } }, onDelete: { deleting = v }, onDeleteAll: { deletingAll = v.peptideId }, onHistory: { sheet = .history(v) })
                    }
                } header: { Text(t("stock_sealed")).id("sealed") }
            }

            if !done.isEmpty {
                Section(t("stock_finished")) {
                    ForEach(done) { v in
                        Button { sheet = .history(v) } label: {
                            HStack {
                                Text("\(data.peptide(v.peptideId)?.name ?? v.peptideId) · \(jsNumberString(v.strengthMg)) mg")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                            .rowActions { Button(t("stock_delete"), role: .destructive) { store.mutate { $0.removeVial(v.id) } } }
                        #if os(iOS)
                        .contextMenu {
                            Button { sheet = .history(v) } label: { Label(t("ios_vial_history"), systemImage: "clock") }
                            Button(role: .destructive) { store.mutate { $0.removeVial(v.id) } } label: { Label(t("stock_delete"), systemImage: "trash") }
                        }
                        #endif
                    }
                }
            }

            if query.isEmpty && settings.waterAtBottom == true { waterShelf(mine, settings) }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(t("stock_28_day_note"), systemImage: "info.circle").font(.subheadline.weight(.semibold))
                    Text(t("stock_bud_explainer")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .readableWidth()
        .debugAnchor(proxy)
        }
        }
        }
        .navigationTitle(t("stock_title"))
        .profileChip()
        .searchable(text: $search, prompt: Text(t("ios_stock_search")))
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                Picker(t("ios_log_view"), selection: $tableOn) {
                    Label(t("ios_log_list"), systemImage: "list.bullet").tag(false)
                    Label(t("ios_log_table"), systemImage: "tablecells").tag(true)
                }
                .pickerStyle(.segmented)
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(t("ios_stock_filter"), selection: $typeFilter) {
                        Text(t("ios_stock_type_all")).tag(StockTypeFilter.all)
                        Text(t("ios_stock_type_vials")).tag(StockTypeFilter.vials)
                        Text(t("ios_stock_type_liquids")).tag(StockTypeFilter.liquids)
                        Text(t("ios_stock_type_packs")).tag(StockTypeFilter.packs)
                    }
                } label: { Label(t("ios_stock_filter"), systemImage: typeFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(t("ios_stock_sort"), selection: Binding(get: { settings.stockSort }, set: { value in
                        store.mutate { $0.settings.stockSort = value }
                    })) {
                        Text(t("ios_stock_sort_alpha")).tag(StockSort.alphabetical)
                        Text(t("ios_stock_sort_date")).tag(StockSort.dateAdded)
                        Text(t("ios_stock_sort_newest")).tag(StockSort.newestFirst)
                    }
                } label: { Label(t("ios_stock_sort"), systemImage: "arrow.up.arrow.down") }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { sheet = .add } label: { Label(t("ios_stock_add"), systemImage: "square.and.pencil") }
                    Button { sheet = .scan } label: { Label(t("ios_scan_title"), systemImage: "camera.viewfinder") }
                } label: { Label(t("ios_stock_add"), systemImage: "plus") }
            }
        }
        .onAppear { now = nowMillis() }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if sheet == nil, args.contains("-stockScan") { sheet = .scan }
            // `-addVial`: the add-a-bottle form, as the button opens it.
            if sheet == nil, args.contains("-addVial") { sheet = .add }
            // `-vialLeft`: the amount-left form for the first open vial.
            if sheet == nil, args.contains("-vialLeft"), let v = store.data.mine.vials.first(where: { $0.state == .reconstituted && !isPack($0) }) { sheet = .left(v) }
        }
        #endif
        // Deliberately empty. With these two handlers in place the Mac shows the first sheet at once; without
        // them it sat unshown until the window was moved. Found by bisecting; the cause is not understood.
        .onChange(of: sheet?.id) { }
        .sheet(item: $sheet) { s in
            NavigationStack {
                switch s {
                case .add: AddVialForm()
                case .scan: AddVialForm(scanFirst: true)
                case .edit(let v): AddVialForm(editingVial: v)
                case .history(let v): VialHistoryView(vial: v)
                case .left(let v): AddVialForm(editingVial: v)
                case .reconstitute(let v): AddVialForm(alreadyMixed: true, editingVial: v)
                case .topUp(let v): TopUpForm(vial: v)
                case .transfer(let v): TransferToSprayForm(vial: v)
                case .tabletSize(let vs): TabletSizeForm(vials: vs)
                case .editAll(let vs): BulkVialEditForm(vials: vs)
                case .addBottle: AddBottleForm()
                case .useBottle(let b): UseElsewhereForm(bottle: b)
                }
            }
            .onAppear { } // see the onChange above
        }
        .confirmationDialog(t("stock_mark_empty"), isPresented: Binding(get: { finishing != nil }, set: { if !$0 { finishing = nil } }), titleVisibility: .visible) {
            Button(t("stock_mark_empty")) {
                if let v = finishing { store.mutate { $0.updateVial(v.id) { $0.state = .finished } } }
                finishing = nil
            }
        }
        // Never the whole group: one tap, one vial, the oldest of them.
        .confirmationDialog(t("stock_delete_vial"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(t("stock_delete"), role: .destructive) {
                if let v = deleting { store.mutate { $0.removeVial(v.id) } }
                deleting = nil
            }
        } message: { Text(t("stock_delete_tip")) }
        // Every vial of one compound: said in numbers, so it cannot be a slip.
        .confirmationDialog(deleteAllTitle, isPresented: Binding(get: { deletingAll != nil }, set: { if !$0 { deletingAll = nil } }), titleVisibility: .visible) {
            Button(t("ios_stock_delete_all_confirm", ["n": .number(Double(deleteAllVials.count))]), role: .destructive) {
                if let id = deletingAll { store.mutate { $0.removeAllVials(of: id) } }
                deletingAll = nil
            }
            Button(t("cancel"), role: .cancel) { deletingAll = nil }
        } message: {
            let live = deleteAllVials.filter { $0.state != .finished && $0.state != .discarded }.count
            Text(t("ios_stock_delete_all_msg", ["n": .number(Double(deleteAllVials.count)), "live": .number(Double(live))]))
        }
    }

    /// Each compound on the shelf that has a plan, the soonest to run out first.
    @ViewBuilder private func runningOut(_ usable: [Vial], ctx: RowContext) -> some View {
        let soon = Set(usable.map(\.peptideId)).compactMap { id -> (id: String, at: Millis?)? in
            switch ctx.outlook(id) {
            case .runsOut(let at): (id, at)
            case .beyondHorizon: (id, nil)
            case .unknown: nil
            }
        }.sorted { ($0.at ?? .infinity, $0.id) < ($1.at ?? .infinity, $1.id) }
        if !soon.isEmpty {
            Section(t("ios_stock_running_out")) {
                ForEach(showAllRunningOut ? soon : Array(soon.prefix(Self.runningOutShown)), id: \.id) { item in
                    let days = item.at.map { max(0, ((startOfLocalDay($0) - startOfLocalDay(ctx.now)) / DAY_MS).rounded()) }
                    let low = days.map { $0 <= ctx.data.settings.lowStockDays } ?? false
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ctx.data.peptide(item.id)?.name ?? item.id).font(.subheadline.weight(.semibold))
                            Text(item.at.map { t("ios_stock_runs_out_on", ["date": .string(formatDate($0, nowMs: ctx.now))]) } ?? t("ios_stock_over_year"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let days {
                            if low { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.rose.color).accessibilityLabel(t("ios_day_low")) }
                            Text(t("count_days", ["n": .number(days)])).font(.headline.monospacedDigit())
                                .foregroundStyle(low ? Tone.rose.color : Color.primary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if soon.count > Self.runningOutShown {
                    Button {
                        withAnimation { showAllRunningOut.toggle() }
                    } label: {
                        Label(showAllRunningOut ? t("ios_stock_show_fewer") : t("ios_stock_show_all", ["n": .number(Double(soon.count))]),
                              systemImage: showAllRunningOut ? "chevron.up" : "chevron.down")
                            .font(.subheadline)
                    }
                }
            }
        }
    }

    private var deleteAllVials: [Vial] {
        guard let id = deletingAll else { return [] }
        return store.data.mine.vials.filter { $0.peptideId == id }
    }

    private var deleteAllTitle: String {
        guard let id = deletingAll else { return "" }
        return t("ios_stock_delete_all_title", ["n": .number(Double(deleteAllVials.count)), "name": .string(store.data.peptide(id)?.name ?? id)])
    }

    /// Water, on its own shelf: none of the vial arithmetic applies to it.
    @ViewBuilder private func waterShelf(_ mine: AppData, _ settings: DosebookCore.Settings) -> some View {
        let live = mine.diluents.filter { $0.state != .finished && $0.state != .discarded }
        let rows = shelfRows(live, now, grouped: settings.groupIdenticalVials == true)
        let stock = diluentStock(mine.diluents, .bacteriostatic, now)
        Section {
            if live.isEmpty {
                Text(t("stock_water_section_desc")).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                let b = row.bottle
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(diluentName(b.kind)).font(.subheadline)
                        Pill(text: bottleStateName(b.state), tone: b.state == .sealed ? .neutral : .tangerine)
                        if !bottleUsable(b, now) { Pill(text: t("stock_bottle_unusable"), tone: .rose) }
                        Spacer()
                        // A group of sealed bottles counts rather than measures.
                        Text(row.count > 1 ? t("stock_bottles_each", ["n": .number(Double(row.count)), "ml": .string(trim(b.volumeMl, 1))])
                             : t("stock_bottle_left", ["left": .string(trim(bottleRemainingMl(b), 1)), "total": .string(trim(b.volumeMl, 1))]))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    FlowLayout(spacing: 6) {
                        if b.state == .sealed { Button(t("stock_open_bottle")) { store.mutate { $0.openDiluent(b.id) } } }
                        if b.state != .discarded && bottleRemainingMl(b) > 0 { Button(t("stock_used_elsewhere")) { sheet = .useBottle(b) } }
                        if b.state != .discarded { Button(t("stock_discard")) { store.mutate { $0.updateDiluent(b.id) { $0.state = .discarded } } } }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
                .rowActions { Button(t("stock_remove_bottle"), role: .destructive) { store.mutate { $0.removeDiluent(b.id) } } }
            }
            Button { sheet = .addBottle } label: { Label(t("stock_add_bottle"), systemImage: "plus") }
            FooterRow {
            if stock.remainingMl > 0 {
                Text(t("stock_water_across", ["ml": .string(trim(stock.remainingMl, 1)), "n": .number(Double(stock.bottles))]))
            }
        }
        } header: {
            Text(t("stock_water_section"))
        } footer: { FooterWrap {
            if stock.remainingMl > 0 {
                Text(t("stock_water_across", ["ml": .string(trim(stock.remainingMl, 1)), "n": .number(Double(stock.bottles))]))
            }
        }}
    }
}

/// Everything a row needs to answer for its compound, computed once per screen.
struct RowContext {
    var data: AppData
    var now: Millis
    var palette: Palette
    var scale: SyringeScale { (syringeById(data.settings.defaultSyringeId ?? "") ?? SYRINGES[2]).scale }
    private var active: [DoseProtocol] { data.mine.protocols.filter(\.active) }

    func protocolFor(_ peptideId: String) -> DoseProtocol? { active.first { $0.peptideId == peptideId } }
    func doseFor(_ peptideId: String) -> Double { protocolFor(peptideId).map { scheduledDoseMcg($0, now) } ?? 0 }
    func timesPerDay(_ peptideId: String) -> Int {
        guard let p = protocolFor(peptideId) else { return 1 }
        return dosesPerDoseDay(phaseSpanAt(p, now)?.schedule ?? p.schedule)
    }
    /// When the whole shelf of each compound runs out, spent against its plan. Once per
    /// compound rather than per row: the walk loops over a year of scheduled doses.
    let outlooks: [String: SupplyOutlook]

    init(data: AppData, now: Millis) {
        self.data = data
        self.now = now
        var out: [String: SupplyOutlook] = [:]
        palette = TodayModel.palette(data, now: now)
        for id in Set(data.mine.vials.map(\.peptideId)) {
            guard let p = data.mine.protocols.first(where: { $0.active && $0.peptideId == id }) else { out[id] = .unknown; continue }
            let container = containerForDose(data.peptide(id)?.preparation, p.route)
            out[id] = supplyOutlook(stockFor(data.mine.vials, id, scheduledDoseMcg(p, now), now, container), p, now)
        }
        outlooks = out
    }

    /// The colour the compound has on Now and its chart; grey when it has none there.
    func tone(_ peptideId: String) -> Tone {
        data.mine.protocols.first { $0.active && $0.peptideId == peptideId }.flatMap { palette.byProtocol[$0.id] }
            ?? palette.byPeptide[peptideId] ?? .neutral
    }
    func outlook(_ peptideId: String) -> SupplyOutlook { outlooks[peptideId] ?? .unknown }
    func shipping(_ v: Vial) -> Double { shippingShare(v, data.mine.vials, data.mine.orders) }
}

struct VialAction {
    var title: String
    var icon: String?
    var prominent = false
    var run: () -> Void
    init(_ title: String, _ icon: String?, prominent: Bool = false, run: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.prominent = prominent; self.run = run
    }
}

private struct VialRow: View {
    var vial: Vial
    /// Present when the row stands for several identical vials; `vial` is the oldest.
    var group: VialGroup?
    var ctx: RowContext
    var actions: [VialAction]
    var onEdit: () -> Void
    var onEditAll: (() -> Void)? = nil
    var onDelete: () -> Void
    var onDeleteAll: (() -> Void)? = nil
    var onHistory: (() -> Void)? = nil

    var body: some View {
        let v = vial
        let data = ctx.data
        let st = vialStatus(v, nowMs: ctx.now)
        let budSoon = st.daysToBud.map { $0 < data.settings.budWarningDays } ?? false
        let spray = isSpray(v), pack = isPack(v)
        let dose = ctx.doseFor(v.peptideId)
        let marks = !spray && !pack && dose > 0 ? marksFromVial(v, dose, ctx.scale) : nil
        let many = (group?.count ?? 1) > 1
        let remainingMcg = group?.remainingMcg ?? st.remainingMcg
        let rowCost = group != nil ? group!.cost : v.cost
        let rowSupplier = group != nil ? group!.supplier : v.supplier
        let rowCurrency = (group != nil ? group!.currency : v.currency) ?? data.settings.currency
        let rowShipping = group.map { $0.vials.reduce(0) { $0 + ctx.shipping($1) } } ?? ctx.shipping(v)
        let strengthTotal = group.map { $0.strengthMg * Double($0.count) } ?? v.strengthMg
        let expiresAt = group != nil ? group!.expiresAt : v.expiresAt

        HStack(alignment: .top, spacing: 12) {
            Group {
                if pack { PackGlyph(fraction: st.fractionRemaining, state: v.state, tone: ctx.tone(v.peptideId).color) }
                else { VialGlyph(fraction: st.fractionRemaining, state: v.state, tone: ctx.tone(v.peptideId).color) }
            }
            VStack(alignment: .leading, spacing: 5) {
                FlowLayout(spacing: 6) {
                    Text(data.peptide(v.peptideId)?.name ?? v.peptideId).font(.subheadline.weight(.medium))
                    Text("\(jsNumberString(v.strengthMg)) mg").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    if spray { Pill(text: t("stock_nasal_spray_badge"), tone: .grape) }
                    if let rowSupplier { Pill(text: rowSupplier) }
                    if many, let g = group { Pill(text: pack ? t("count_packs", ["n": .number(Double(g.count))]) : t("count_vials", ["n": .number(Double(g.count))]), tone: .sky) }
                    if st.expired { Pill(text: t("stock_past_date"), tone: .rose) }
                    else if budSoon { Pill(text: t("stock_use_soon"), tone: .tangerine) }
                }
                if let contents = blendContents(data.peptide(v.peptideId)) { Text(contents).font(.caption).foregroundStyle(.secondary) }
                details(v, st, spray: spray, pack: pack, marks: marks, dose: dose, many: many, strengthTotal: strengthTotal, expiresAt: expiresAt, budSoon: budSoon)
                    .font(.caption).foregroundStyle(.secondary)

                if (v.state == .sealed || v.state == .reconstituted), strengthTotal.isFinite, strengthTotal > 0, remainingMcg.isFinite {
                    let fraction = min(1, max(0, remainingMcg / (strengthTotal * 1000)))
                    let percent = t("ios_stock_percent_left", ["percent": .string(trim(fraction * 100, 0))])
                        + (liquidMlLeft(v, remainingMcg: remainingMcg).map { " · \(trim($0, 2)) mL" } ?? "")
                    HStack(spacing: 12) {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .tint(ctx.tone(v.peptideId).color)
                            .accessibilityLabel(t("stock_remaining"))
                            .accessibilityValue(percent)
                        Text(percent)
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 6)
                    // Said in words and a symbol: the colour belongs to the compound.
                    if v.state == .reconstituted && fraction <= 0.2 {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                            Text(t("ios_vial_nearly_empty"))
                        }
                            .font(.caption.weight(.semibold)).foregroundStyle(Tone.rose.color)
                    }
                }

                if dose > 0 && v.state != .onOrder {
                    let n = (remainingMcg / dose).rounded(.down)
                    let times = ctx.timesPerDay(v.peptideId)
                    (Text(jsNumberString(n)).foregroundColor(Tone.tangerine.color).monospacedDigit()
                     + Text(" " + t("stock_more_doses_suffix", ["n": .number(n), "per": .string(formatDoseWithIu(ctx.data.peptide(v.peptideId), dose)), "where": .string(many ? t("stock_across_these_vials") : t("stock_in_this_vial"))])
                            + (times > 1 ? " · " + t("stock_times_per_day", ["n": .number(Double(times))]) : "")
                            + " · " + t("stock_left_suffix", ["amount": .string(formatDoseWithIu(ctx.data.peptide(v.peptideId), remainingMcg))])).foregroundColor(.secondary))
                        .font(.caption)
                }
                switch ctx.outlook(v.peptideId) {
                case .runsOut(let at): Text(t("stock_runs_out_line", ["date": .string(formatDate(at, nowMs: ctx.now))])).font(.caption2).foregroundStyle(.tertiary)
                case .beyondHorizon: Text(t("stock_over_a_year")).font(.caption2).foregroundStyle(.tertiary)
                case .unknown: EmptyView()
                }
                if let rowCost {
                    let parts = [
                        formatMoney(rowCost, rowCurrency) + (many ? t("stock_in_total_suffix") : "")
                            + (rowShipping > 0 ? t("stock_shipping_suffix", ["money": .string(formatMoney(rowShipping, rowCurrency))]) : "")
                            + (dose > 0 ? t("stock_a_dose_suffix", ["money": .string(formatMoney((rowCost + rowShipping) / strengthTotal * (dose / 1000), rowCurrency))]) : ""),
                        many && (group?.unpricedCount ?? 0) > 0 ? t("stock_unpriced_count", ["n": .number(Double(group!.unpricedCount))]) : nil,
                    ].compactMap { $0 }
                    Text(parts.joined(separator: " · ")).font(.caption2).foregroundStyle(.tertiary)
                }
                HStack(spacing: 16) {
                    Button(action: onEdit) {
                        Text(t(many ? "ios_vial_edit_one" : "ios_vial_edit"))
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    if many, let onEditAll, let g = group {
                        Button(action: onEditAll) {
                            Text(t("ios_vial_edit_all", ["n": .number(Double(g.count))]))
                                .frame(minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                    }
                    Menu {
                        menuItems
                    } label: {
                        Label(t("more"), systemImage: "ellipsis")
                            .frame(minHeight: 32)
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onEdit) { Label(t(many ? "ios_vial_edit_one" : "ios_vial_edit"), systemImage: "pencil") }
            if many, let onEditAll, let g = group {
                Button(action: onEditAll) { Label(t("ios_vial_edit_all", ["n": .number(Double(g.count))]), systemImage: "square.on.square") }
            }
            menuItems
        }
    }

    @ViewBuilder private var menuItems: some View {
        let v = vial
        let data = ctx.data
        let many = (group?.count ?? 1) > 1
        if let onHistory { Button(action: onHistory) { Text(t("ios_vial_history")) }; Divider() }
        ForEach(actions.indices, id: \.self) { i in
            let a = actions[i]
            Button(action: a.run) { actionLabel(a) }
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            Label(t(many ? "stock_delete_one" : "stock_delete"), systemImage: "trash")
        }
        if let onDeleteAll, data.mine.vials.filter({ $0.peptideId == v.peptideId }).count > 1 {
            Button(role: .destructive, action: onDeleteAll) {
                Label(t("ios_stock_delete_all", ["name": .string(data.peptide(v.peptideId)?.name ?? v.peptideId)]), systemImage: "trash.slash")
            }
        }
    }

    // Text only: icon labels collapse to icon-only inside a list row's flow.
    private func actionLabel(_ a: VialAction) -> some View { Text(a.title).fixedSize() }

    @ViewBuilder private func details(_ v: Vial, _ st: VialStatus, spray: Bool, pack: Bool, marks: Double?, dose: Double, many: Bool,
                                      strengthTotal: Double, expiresAt: Millis?, budSoon: Bool) -> some View {
        FlowLayout(spacing: 12) {
            if v.state == .onOrder {
                Text(t("stock_not_here_yet"))
                if let at = v.acquiredAt { Text(t("ios_stock_ordered", ["date": .string(formatDate(at, nowMs: ctx.now))])) }
            } else if v.state == .reconstituted, v.diluentMl != nil {
                Text(formatConcentration(st.concentrationMcgPerMl)).monospacedDigit()
                Text(t("log_ml_left", ["ml": .string(trim(st.remainingMl, 2))])).monospacedDigit()
                if let marks { Text(t("ios_units_per", ["marks": .string(trim(marks, 2)), "dose": .string(formatDose(dose))])).monospacedDigit() }
                if spray, mcgPerSpray(v) > 0 { Text(t("ios_stock_a_press", ["dose": .string(formatDose(mcgPerSpray(v)))])).monospacedDigit() }
                if spray { Text(t("stock_presses_left", ["n": .number(spraysRemaining(v))])) }
                if spray, let at = v.reconstitutedAt { Text(t("stock_filled", ["date": .string(formatDate(at, nowMs: ctx.now))])) }
                if !spray, let bud = v.budAt {
                    Text(t("stock_use_by", ["date": .string(formatDate(bud, nowMs: ctx.now))])).foregroundStyle(budSoon ? Tone.rose.color : .secondary)
                }
                if isLiquid(v) { Text(t("stock_ready_made_badge")) }
                if isLiquid(v), let expiresAt { Text("\(t("stock_expires_word")) \(formatDate(expiresAt, nowMs: ctx.now))") }
            } else {
                if pack {
                    Text(t("stock_tablets_left", ["n": .number(tabletsRemaining(v))])).monospacedDigit()
                    if mgPerTablet(v) > 0 { Text(t("stock_per_tablet", ["mg": .string(trim(mgPerTablet(v), 3))])).monospacedDigit() }
                    else { Text(t("stock_no_tablet_size")).foregroundStyle(Tone.rose.color) }
                } else if isLiquid(v) {
                    // An oil or other ready-made liquid is not a powder.
                    Text(t("stock_ready_made_badge"))
                    if let ml = v.diluentMl, ml > 0 {
                        Text(formatConcentration(st.concentrationMcgPerMl)).monospacedDigit()
                        Text("\(trim(ml, 2)) mL").monospacedDigit()
                    }
                } else {
                    Text(t("stock_lyophilised"))
                }
                if many { Text(t("stock_mg_in_total", ["mg": .string(trim(strengthTotal, 2))])).monospacedDigit() }
                if let expiresAt { Text("\(many ? t("stock_first_expires") : t("stock_expires_word")) \(formatDate(expiresAt, nowMs: ctx.now))") }
            }
        }
    }
}
