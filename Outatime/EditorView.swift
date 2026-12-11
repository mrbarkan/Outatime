import SwiftUI

struct EditorView: View {
    @Environment(Store.self) private var store
    @AppStorage("targetHours") private var targetHours = 8.0
    @AppStorage("excludedFromTarget") private var excluded = Activity.defaultExcluded
    @AppStorage("hourHeight") private var hourHeight = 56.0
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var naming = false
    @State private var templateName = ""
    @State private var pendingTemplate: DayTemplate?
    @State private var selection: Set<Entry.ID> = []
    @State private var showStats = false
    @AppStorage("bankSince") private var bankSince = 0.0
    @FocusState private var sidebarFocused: Bool
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.undoManager) private var undo
    private static let zoomLevels = [40.0, 56, 84, 126, 189]

    var body: some View {
        let month = day.startOfMonth
        let dayEntries = store.entries(on: day)
        let cal = Calendar.current
        let target = store.target(hours: targetHours, excluded: excluded)
        let monthBalance = store.balance(cal.dateInterval(of: .month, for: month)!, target).balance
        let weeks = Dictionary(grouping: month.daysInMonth) { cal.dateInterval(of: .weekOfYear, for: $0)!.start }
            .sorted { $0.key < $1.key }.map(\.value)
        // One scale for the month's bars, so a longer day draws a longer bar.
        let scale = max(target.seconds * 1.25, store.entries(inMonth: month).reduce(into: [Date: TimeInterval]()) {
            $0[cal.startOfDay(for: $1.start), default: 0] += $1.duration }.values.max() ?? 0, 3600)
        NavigationSplitView {
            // ⌘-click deselection is ignored, so there is always a day to show.
            List(selection: Binding(get: { day }, set: { if let d = $0 { day = d } })) {
                ForEach(weeks, id: \.first) { days in
                    Section {
                        ForEach(days, id: \.self) { d in
                            let totals = store.totals(on: d)
                            DayRow(day: d, totals: totals, worked: totals.worked(excluding: excluded),
                                   credited: target.credited(totals, on: d), scale: scale,
                                   owed: target.owed(on: d),
                                   off: target.daysOff.contains(d.dayKey) ? .holiday : (target.booked[d.dayKey] ?? 0) > 0 ? .timeOff : nil,
                                   // The highlight is only accent-coloured while the list is focused in the active window;
                                   // backgroundProminence doesn't report that in a sidebar list.
                                   selected: d == day && sidebarFocused && appearsActive)
                        }
                    } header: {
                        if days == weeks.first {
                            HStack {
                                Text(month, format: .dateTime.month(.wide).year())
                                Text(signed(monthBalance)).monospacedDigit()
                                    .foregroundStyle(monthBalance >= 0 ? .green : .red)
                                Spacer()
                                Button("Previous Month", systemImage: "chevron.left") { shiftMonth(-1) }
                                Button("Next Month", systemImage: "chevron.right") { shiftMonth(1) }
                            }
                            .buttonStyle(.borderless).labelStyle(.iconOnly)
                        }
                    } footer: {
                        weekTotal(days, target)
                    }
                }
            }
            .focused($sidebarFocused)
            .navigationSplitViewColumnWidth(min: 280, ideal: 300)
        } detail: {
            DayTimeline(day: day, entries: dayEntries, selection: $selection)
                .safeAreaInset(edge: .bottom) { summary(dayEntries) }
                .navigationTitle(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        }
        // Finder-style toolbar: back/forward capsule and title on the left, grouped controls on the right.
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("Previous Day", systemImage: "chevron.left") { shiftDay(-1) }.keyboardShortcut("[")
                Button("Today") { day = Calendar.current.startOfDay(for: .now) }
                    .keyboardShortcut("t").disabled(Calendar.current.isDateInToday(day))
                Button("Next Day", systemImage: "chevron.right") { shiftDay(1) }.keyboardShortcut("]")
            }
            ToolbarItemGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(-1) }
                    .keyboardShortcut("-").disabled(hourHeight <= Self.zoomLevels.first!)
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(1) }
                    .keyboardShortcut("=").disabled(hourHeight >= Self.zoomLevels.last!)
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button("Stats", systemImage: "chart.bar.xaxis") { showStats.toggle() }
                    .popover(isPresented: $showStats) {
                        StatsView(stats: Stats(store.entries, target: target,
                                               bankSince: bankSince > 0 ? Date(timeIntervalSinceReferenceDate: bankSince) : target.since,
                                               carried: store.carried))
                    }
            }
            ToolbarItem {
                Button("Objectives", systemImage: "flag.pattern.checkered") { store.editingObjectives = true }
            }
            ToolbarItemGroup {
                Button("Hours Bank", systemImage: "building.columns") { store.editingBank = true }
                Button("Add Entry", systemImage: "plus") { store.undoable(undo) { store.addEntry(on: day) } }
                Menu("Templates", systemImage: "doc.on.doc") {
                    Button("Save Day as Template…") { templateName = ""; naming = true }
                        .disabled(dayEntries.isEmpty)
                    if !store.templates.isEmpty { Divider() }
                    ForEach(store.templates) { t in
                        Menu(t.name) {
                            Button("Apply to This Day") {
                                if dayEntries.isEmpty { store.undoable(undo) { store.apply(t, to: day) } } else { pendingTemplate = t }
                            }
                            Button("Delete Template", role: .destructive) { store.templates.removeAll { $0.id == t.id } }
                        }
                    }
                }
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Monthly Report (Excel)…") {
                        save(store.monthReport(month, target: target), as: .xlsx, suggestedName: exportName(month, ".xlsx"))
                    }
                    Button("Master Workbook (Excel)…") {
                        save(store.masterWorkbook(target: target), as: .xlsx, suggestedName: "Outatime Master.xlsx")
                    }
                    // The month on screen, so last month's clients can still be billed early in this one.
                    let clients = store.billedClients(inMonth: month)
                    if !clients.isEmpty { Divider() }
                    ForEach(clients) { p in
                        Button("Monthly Report — \(p.name) (Excel)…") {
                            save(store.clientReport(p, month: month), as: .xlsx, suggestedName: clientExportName(month, p.name))
                        }
                    }
                    Divider()
                    Button("Daily Summary CSV…") {
                        save(Data(CSV.daily(store.entries(inMonth: month), month: month, target: target).utf8), as: .commaSeparatedText, suggestedName: exportName(month, " daily.csv"))
                    }
                    Button("Entries CSV…") {
                        save(Data(store.entriesCSV(month).utf8), as: .commaSeparatedText, suggestedName: exportName(month, " entries.csv"))
                    }
                }
            }
        }
        .alert("Save Day as Template", isPresented: $naming) {
            TextField("Name", text: $templateName)
            Button("Save") { store.templates.append(DayTemplate(name: templateName, entries: dayEntries)) }
                .disabled(templateName.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Replace this day's entries with “\(pendingTemplate?.name ?? "")”?",
                            isPresented: Binding(get: { pendingTemplate != nil }, set: { if !$0 { pendingTemplate = nil } })) {
            Button("Replace", role: .destructive) { if let t = pendingTemplate { store.undoable(undo) { store.apply(t, to: day) } } }
        }
        .sheet(isPresented: Binding(get: { store.editingObjectives }, set: { store.editingObjectives = $0 })) { ObjectivesView() }
        .sheet(isPresented: Binding(get: { store.editingBank }, set: { store.editingBank = $0 })) { HoursBankView() }
        .onChange(of: day) { selection = [] }
        .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private func shiftDay(_ days: Int) {
        day = Calendar.current.date(byAdding: .day, value: days, to: day)!
    }

    private func shiftMonth(_ months: Int) {
        day = Calendar.current.date(byAdding: .month, value: months, to: day.startOfMonth)!
    }

    private func zoom(_ step: Int) {
        let levels = Self.zoomLevels
        let i = levels.lastIndex { $0 <= hourHeight } ?? 0
        hourHeight = levels[(i + step).clamped(to: 0...(levels.count - 1))]
    }

    /// The days of one week shown in this month: what was worked and the balance, once any of it is past.
    @ViewBuilder private func weekTotal(_ days: [Date], _ target: Target) -> some View {
        let cal = Calendar.current
        let w = store.balance(DateInterval(start: days.first!, end: cal.date(byAdding: .day, value: 1, to: days.last!)!), target)
        if days.first! <= .now {
            HStack {
                Text("Week \(cal.component(.weekOfYear, from: days.first!))")
                Spacer()
                Text(w.worked.hm)
                Text(signed(w.balance)).foregroundStyle(w.balance >= 0 ? .green : .red)
                    .frame(width: 56, alignment: .trailing)
            }
            .font(.caption).monospacedDigit()
        }
    }

    private func summary(_ entries: [Entry]) -> some View {
        let t = Store.totals(entries)
        let target = store.target(hours: targetHours, excluded: excluded)
        let balance = target.credited(t, on: day) - target.owed(on: day)
        return HStack(spacing: 14) {
            ForEach(Activity.allCases.filter { $0 == .work || t[$0, default: 0] > 0 }) { a in
                Label(t[a, default: 0].hm, systemImage: a.symbol).foregroundStyle(a.color)
            }
            Spacer()
            Text("Balance \(balance >= 0 ? "+" : "−")\(abs(balance).hm)")
                .fontWeight(.semibold)
                .foregroundStyle(balance >= 0 ? .green : .secondary)
            Stepper("Target \(targetHours.formatted())h", value: $targetHours, in: 0...16, step: 0.5)
                .controlSize(.small)
        }
        .font(.callout).monospacedDigit()
        .padding(.horizontal, 16).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
    }
}

/// "+0h 35m" / "−1h 05m"
func signed(_ t: TimeInterval) -> String { (t >= 0 ? "+" : "−") + abs(t).hm }

private struct DayRow: View {
    let day: Date
    let totals: [Activity: TimeInterval]
    let worked: TimeInterval
    let credited: TimeInterval  // worked, Extra and Travel at their rates
    let scale: TimeInterval  // the month's longest bar
    let owed: TimeInterval
    let off: LogKind?  // a holiday, or time off from the bank
    let selected: Bool  // on the accent highlight everything goes white

    var body: some View {
        let cal = Calendar.current
        let today = cal.isDateInToday(day)
        let balance = credited - owed
        HStack(spacing: 10) {
            Text(day, format: .dateTime.weekday(.abbreviated).day())
                .fontWeight(today ? .bold : .regular)
                .foregroundStyle(selected ? Color.white : today ? Color.accentColor : cal.isDateInWeekend(day) ? Color.secondary : Color.primary)
            Spacer()
            if let off { Image(systemName: off.symbol).foregroundStyle(selected ? Color.white : Color.secondary) }
            // A past workday with nothing logged shows its shortfall, so a forgotten day can't hide.
            if !totals.isEmpty || owed > 0 {
                bar(selected: selected)
                // Fixed widths keep every bar in one column.
                Text(worked.hm).foregroundStyle(selected ? Color.white : Color.primary)
                    .frame(width: 58, alignment: .trailing)
                // Today is still in progress: a shortfall isn't alarming yet.
                Text(signed(balance)).fontWeight(.medium)
                    .foregroundStyle(selected ? Color.white : balance >= 0 ? Color.green : today ? Color.secondary : Color.red)
                    .frame(width: 56, alignment: .trailing)
            }
        }
        .font(.callout).monospacedDigit()
        .padding(.vertical, 3)
    }

    /// The day's activities stacked on the month's scale, with a tick at the target on days that owe one.
    private func bar(selected: Bool) -> some View {
        let width: CGFloat = 64
        return HStack(spacing: 0) {
            ForEach(Activity.allCases.filter { totals[$0, default: 0] > 0 }) { a in
                (selected ? Color.white.opacity(a == .work ? 1 : 0.55) : a.color)
                    .frame(width: width * min(1, totals[a]! / scale))
            }
        }
        .frame(width: width, height: 6, alignment: .leading)
        .background(selected ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.quaternary))
        .clipShape(.capsule)
        .overlay(alignment: .leading) {
            if owed > 0 {
                Capsule().fill(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.6)))
                    .frame(width: 2, height: 12)
                    .offset(x: width * min(1, owed / scale) - 1)
            }
        }
    }
}

/// Calendar-style day view: drag a block to move it, drag its top/bottom edge to resize, click to edit, double-click empty space to add.
private struct DayTimeline: View {
    @Environment(Store.self) private var store
    let day: Date
    let entries: [Entry]
    @Binding var selection: Set<Entry.ID>
    @State private var anchor: Entry.ID?  // where a ⇧-click range starts
    @Environment(\.undoManager) private var undo
    @AppStorage("hourHeight") private var hourHeight = 56.0
    private let gutter: CGFloat = 48

    var body: some View {
        let dayStart = Calendar.current.startOfDay(for: day)
        ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { h in
                            HStack(alignment: .top, spacing: 6) {
                                Text(dayStart.addingTimeInterval(TimeInterval(h) * 3600), format: .dateTime.hour())
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .frame(width: gutter - 6, alignment: .trailing).offset(y: -7)
                                Rectangle().fill(.separator).frame(height: 1)
                            }
                            .frame(height: hourHeight, alignment: .top)
                            .id(h)
                        }
                    }
                    let floors = TimelineBlock.floors(entries, dayStart: dayStart, hourHeight: hourHeight)
                    ForEach(entries) { entry in
                        let selected = selection.contains(entry.id)
                        TimelineBlock(entry: store.binding(for: entry), others: entries.filter { $0.id != entry.id }, dayStart: dayStart,
                                      hourHeight: hourHeight, floor: floors[entry.id] ?? 0, selected: selected,
                                      // Right-clicking a selected block acts on the whole selection.
                                      actionIDs: selected ? selection : [entry.id],
                                      onClick: { select(entry.id, $0) }, onDelete: { store.undoable(undo) { store.delete(entry.id) } })
                            .padding(.leading, gutter).padding(.trailing, 12)
                    }
                }
                .padding(.vertical, 10)
                .coordinateSpace(name: "timeline")
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { p in
                    let minutes = (((p.y - 10) / hourHeight * 4).rounded(.down) * 15).clamped(to: 0...(23 * 60))
                    store.undoable(undo) { store.addEntry(on: day, at: dayStart.addingTimeInterval(minutes * 60)) }
                }
                .onTapGesture { selection = [] }
            }
            // ⌘A, Esc and Delete, without buttons of their own.
            .background {
                Button { selection = Set(entries.map(\.id)) } label: { EmptyView() }.keyboardShortcut("a")
                Button { selection = [] } label: { EmptyView() }.keyboardShortcut(.cancelAction).disabled(selection.isEmpty)
                Button { store.undoable(undo) { store.delete(selection) }; selection = [] } label: { EmptyView() }
                    .keyboardShortcut(.delete, modifiers: []).disabled(selection.isEmpty)
            }
            .overlay {
                if entries.isEmpty {
                    Text("Double-click to add an entry").foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            .onAppear { proxy.scrollTo(entries.first.map { Calendar.current.component(.hour, from: $0.start) } ?? 8, anchor: .top) }
        }
    }

    /// ⌘-click toggles a block, ⇧-click adds the run from the last one clicked; a plain click starts over.
    private func select(_ id: Entry.ID, _ click: BlockClick) {
        switch click {
        case .plain:
            selection = []
            anchor = id
        case .toggle:
            if selection.remove(id) == nil { selection.insert(id) }
            anchor = id
        case .extend:
            let ids = entries.map(\.id)  // by start
            guard let a = anchor.flatMap(ids.firstIndex), let b = ids.firstIndex(of: id) else { return select(id, .toggle) }
            selection.formUnion(ids[min(a, b)...max(a, b)])
        }
    }
}

enum BlockClick { case plain, toggle, extend }

/// Right-click actions for one block or the selection.
private struct BlockActions: View {
    @Environment(Store.self) private var store
    let ids: Set<Entry.ID>
    let undo: UndoManager?  // the Logbook window's; a context menu's own environment may not carry it
    let onDelete: () -> Void

    var body: some View {
        // Clients only go on billable blocks, so the menu is offered when there's one among them.
        if !store.activeProfiles.isEmpty, store.entries.contains(where: { ids.contains($0.id) && $0.activity.billable }) {
            Menu("Client") {
                Button("No client") { store.undoable(undo) { store.assign(ids, to: nil) } }
                ForEach(store.activeProfiles) { p in Button(p.name) { store.undoable(undo) { store.assign(ids, to: p.id) } } }
            }
        }
        Menu("Activity") {
            ForEach(Activity.allCases) { a in Button(a.label, systemImage: a.symbol) { store.undoable(undo) { store.setActivity(ids, a) } } }
        }
        Divider()
        Button("Delete", role: .destructive) { store.undoable(undo) { store.delete(ids) }; onDelete() }
    }
}

private struct TimelineBlock: View {
    @Environment(Store.self) private var store
    @Binding var entry: Entry
    let others: [Entry]  // same day, for magnetic snapping and shared borders
    let dayStart: Date
    let hourHeight: CGFloat
    let floor: CGFloat  // where the block above ends on screen; a short block stretched to the minimum height reaches past its end
    let selected: Bool
    let actionIDs: Set<Entry.ID>
    let onClick: (BlockClick) -> Void
    let onDelete: () -> Void
    @State private var draft: Entry?  // follows the pointer; settled + written to the store on release
    @State private var dragMode: BlockDrag.Mode?
    @State private var hovering = false
    @State private var editing = false
    @State private var opened: Entry?  // the block as its popover found it: closing the popover makes one undo step
    @Environment(\.undoManager) private var undo

    var body: some View {
        let e = draft ?? entry
        let dragging = draft != nil
        let start = CGFloat(e.start.timeIntervalSince(dayStart) / 3600) * hourHeight
        let natural = CGFloat(e.duration / 3600) * hourHeight
        // Starts below a stretched block above it rather than under it, so neither one's text is covered.
        let top = dragging ? start : max(start, floor)
        let height = max(Self.minHeight, start + natural - top)
        RoundedRectangle(cornerRadius: 6)
            .fill(e.activity.color.opacity(dragging ? 0.4 : hovering ? 0.3 : 0.22))
            .overlay(alignment: .leading) { e.activity.color.frame(width: 3).clipShape(.rect(cornerRadius: 6)) }
            .overlay(alignment: .topLeading) {
                let title = HStack(spacing: 4) {
                    // Touches midnight: the timer ran on from the day before, or into the next.
                    if e.start == dayStart { Image(systemName: "arrow.up.to.line").foregroundStyle(.orange) }
                    if e.end == dayStart + 86400 { Image(systemName: "arrow.down.to.line").foregroundStyle(.orange) }
                    Image(systemName: e.activity.symbol)
                    Text(e.activity.label).fontWeight(.semibold)
                    if let name = e.profile.flatMap({ store.profileNames[$0] }) { Text("· \(name)").fontWeight(.semibold) }
                }
                let span = (Text(e.start, style: .time) + Text(" – ") + (e.end.map { Text($0, style: .time) } ?? Text("running")))
                    .foregroundStyle(.secondary)
                let duration = Text(e.duration.hm).monospacedDigit().foregroundStyle(.secondary)
                Group {
                    if height < 40 {
                        // ponytail: short block — everything on one line, notes joined.
                        HStack(spacing: 6) {
                            title; span; duration
                            if !e.notes.isEmpty { Text("· " + e.notes.joined(separator: " · ")).foregroundStyle(.secondary) }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack { title; Spacer(); duration }
                            span
                            ForEach(Array(e.notes.enumerated()), id: \.offset) { Text("· \($0.element)").foregroundStyle(.secondary) }
                        }
                    }
                }
                .font(.caption).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, height < 40 ? 0 : 3)
                .frame(height: height < 40 ? height : nil)
            }
            .clipped()
            .frame(height: height)
            .contentShape(Rectangle())
            .pointerStyle(dragging ? .grabActive : .grabIdle)
            .gesture(drag(entry.isRunning ? .start : .move))
            // Double-click cuts a 15-minute break in at that spot (it waits out the double-click before opening the editor).
            .onTapGesture(count: 2, coordinateSpace: .named("timeline")) { p in
                store.undoable(undo) { store.insert(.break, at: dayStart + (((p.y - 10) / hourHeight * 12).rounded(.down) * 300), length: 900) }
            }
            .onTapGesture(perform: click)
            .contextMenu { BlockActions(ids: actionIDs, undo: undo) { onClick(.plain) } }
            .overlay { if selected { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) } }
            .onAppear { if store.justAdded == entry.id { store.justAdded = nil; editing = true } }
            .onHover { hovering = $0 }
            .overlay(alignment: .top) { handle(.start, in: height) }
            .overlay(alignment: .bottom) { if !entry.isRunning { handle(.end, in: height) } }
            .overlay(alignment: dragMode == .end ? .bottomTrailing : .topTrailing) {
                if dragging {
                    Text(dragMode == .end ? e.end ?? e.start : e.start, style: .time)
                        .font(.caption).fontWeight(.semibold).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .padding(4)
                }
            }
            .shadow(color: .black.opacity(dragging ? 0.25 : 0), radius: 6, y: 2)
            .popover(isPresented: $editing) { EntryForm(entry: $entry) { editing = false; onDelete() } }
            .onChange(of: editing) {
                if editing { opened = entry } else if let opened { store.record(undo, was: opened); self.opened = nil }
            }
            .offset(y: top)
            .zIndex(dragging ? 2 : 0)
    }

    static let minHeight: CGFloat = 14

    /// A plain click opens the editor; with ⌘ or ⇧ it selects instead.
    private func click() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { onClick(.toggle) } else if flags.contains(.shift) { onClick(.extend) } else { onClick(.plain); editing = true }
    }

    /// Where each block's top edge goes when the one above it was stretched to the minimum height past its end.
    static func floors(_ entries: [Entry], dayStart: Date, hourHeight: CGFloat) -> [Entry.ID: CGFloat] {
        var floors: [Entry.ID: CGFloat] = [:], bottom: CGFloat = 0
        for e in entries.sorted(by: { $0.start < $1.start }) {
            let start = CGFloat(e.start.timeIntervalSince(dayStart) / 3600) * hourHeight
            let top = max(start, bottom)
            floors[e.id] = top
            bottom = top + max(minHeight, start + CGFloat(e.duration / 3600) * hourHeight - top)
        }
        return floors
    }

    /// Resize grip along an edge; its own gesture wins over the block's move gesture. It shrinks on short blocks so
    /// the middle stays grabbable, and a click on it still opens the editor.
    private func handle(_ mode: BlockDrag.Mode, in height: CGFloat) -> some View {
        Color.clear.frame(height: min(8, height / 4))
            .contentShape(Rectangle())
            .overlay {
                Capsule().fill(.primary.opacity(hovering || dragMode == mode ? 0.35 : 0)).frame(width: 28, height: 3)
            }
            .pointerStyle(.frameResize(position: mode == .start ? .top : .bottom))
            .gesture(drag(mode))
            .onTapGesture(perform: click)
    }

    private func drag(_ mode: BlockDrag.Mode) -> some Gesture {
        // Measured in the timeline's space: the block (and the grip on it) moves under the pointer during the drag,
        // so a local-space translation would feed back into itself and jitter.
        DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline"))
            .onChanged { g in
                dragMode = mode
                // Pointer-driven layout must not inherit an animation, or the box lags and stutters behind the mouse.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { draft = moved(g, mode, drop: false) }
            }
            .onEnded { g in
                guard draft != nil else { return }
                let d = moved(g, mode, drop: true)
                // ponytail: with ⌥ a shared border drags the neighbour with it, but only on release — writing the
                // store per pointer move would save the file at 60 Hz. BlockDrag keeps the neighbour ≥ 5 min long.
                withAnimation(.snappy(duration: 0.2)) {
                    store.undoable(undo) {
                        if Self.together, var n = BlockDrag.neighbour(of: entry, mode, in: others) {
                            if mode == .start { n.end = d.start } else { n.start = d.end! }
                            store.binding(for: n).wrappedValue = n
                        }
                        entry = d
                    }
                    draft = nil
                    dragMode = nil
                }
            }
    }

    private func moved(_ g: DragGesture.Value, _ mode: BlockDrag.Mode, drop: Bool) -> Entry {
        // ponytail: 4 pt magnet — under one 5-minute step at the default zoom, so a block can still sit 5 min off an edge.
        BlockDrag.drag(entry, mode, by: g.translation.height / hourHeight * 3600, others: others,
                       dayStart: dayStart, magnet: 4 / hourHeight * 3600, drop: drop, together: Self.together)
    }

    /// ⌥ held: a shared border moves both blocks.
    private static var together: Bool { NSEvent.modifierFlags.contains(.option) }
}

/// Drag math for timeline blocks, kept free of views so it can be tested.
nonisolated enum BlockDrag {
    enum Mode { case move, start, end }
    static let grid: TimeInterval = 300
    static let minLength: TimeInterval = 300

    /// The block sharing the dragged edge; it follows that edge on release. Blocks tracked back to back are
    /// milliseconds apart (and lose sub-seconds when saved), so anything within a second counts as shared.
    static func neighbour(of e: Entry, _ mode: Mode, in others: [Entry]) -> Entry? {
        let touching = { (a: Date?, b: Date?) in a.flatMap { a in b.map { abs(a.timeIntervalSince($0)) < 1 } } ?? false }
        switch mode {
        case .start: return others.first { touching($0.end, e.start) }
        case .end: return others.first { touching($0.start, e.end) }
        case .move: return nil
        }
    }

    /// `e` dragged by `delta` seconds. Edges within `magnet` seconds of another block's edge stick to it; on `drop`
    /// every other dragged edge lands on the 5-minute grid. Only the dragged edge moves — a resize never nudges the
    /// opposite edge, and a move keeps the duration. A resize stops at the next block; `together` (⌥) moves a shared
    /// border instead, and the neighbour follows on release.
    static func drag(_ e: Entry, _ mode: Mode, by delta: TimeInterval, others: [Entry], dayStart: Date,
                     magnet: TimeInterval, drop: Bool, together: Bool = false, now: Date = .now) -> Entry {
        // The shared neighbour moves with this edge, so its edges can't attract it — they'd pin it in place.
        let shared = together ? neighbour(of: e, mode, in: others) : nil
        let walls = others.filter { $0.id != shared?.id }
        let above = walls.compactMap(\.end).filter { $0 <= e.start + 1 }.max()
        let below = walls.map(\.start).filter { $0 >= (e.end ?? now) - 1 }.min()
        let edges = others.filter { $0.id != shared?.id }.flatMap { [$0.start, $0.end].compactMap { $0 } }
        func pull(_ t: Date) -> TimeInterval? {
            edges.map { $0.timeIntervalSince(t) }.filter { abs($0) <= magnet }.min { abs($0) < abs($1) }
        }
        func settle(_ t: Date) -> Date {
            let offset = t.timeIntervalSince(dayStart)
            return t + (pull(t) ?? (drop ? (offset / grid).rounded() * grid - offset : 0))
        }
        let dayEnd = dayStart + 86400
        var d = e
        switch mode {
        case .move:
            var delta = max(delta, dayStart.timeIntervalSince(e.start))
            if let end = e.end { delta = min(delta, dayEnd.timeIntervalSince(end)) }
            d.start += delta
            d.end = d.end.map { $0 + delta }
            // Whichever edge is nearer a magnet wins; otherwise the start settles.
            let shift = [d.start, d.end].compactMap { $0 }.compactMap(pull).min { abs($0) < abs($1) }
                ?? settle(d.start).timeIntervalSince(d.start)
            d.start += shift
            d.end = d.end.map { $0 + shift }
        case .start:
            let floor = shared.map { $0.start + minLength } ?? above ?? dayStart
            d.start = min(max(settle(e.start + delta), floor), (e.end ?? now) - minLength)
        case .end:
            let ceiling = shared.map { ($0.end ?? now) - minLength } ?? below ?? dayEnd
            d.end = max(min(settle((e.end ?? now) + delta), ceiling), e.start + minLength)
        }
        return d
    }
}

private struct EntryForm: View {
    @Environment(Store.self) private var store
    @Binding var entry: Entry
    let onDelete: () -> Void

    var body: some View {
        // The block's own client stays listed after it was removed.
        let clients = store.profiles.filter { !$0.archived || $0.id == entry.profile }
        Form {
            Picker("Activity", selection: $entry.activity) {
                ForEach(Activity.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
            .onChange(of: entry.activity) { if !entry.activity.billable { entry.profile = nil } }
            if entry.activity.billable && !clients.isEmpty {
                Picker("Client", selection: $entry.profile) {
                    Text("No client").tag(Profile.ID?.none)
                    ForEach(clients) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            DatePicker("Start", selection: $entry.start, displayedComponents: .hourAndMinute)
            if entry.isRunning {
                LabeledContent("End") { Text("running") }
            } else {
                DatePicker("End", selection: Binding(get: { entry.end ?? entry.start }, set: { entry.end = $0 }),
                           displayedComponents: .hourAndMinute)
            }
            LabeledContent("Notes") {
                VStack(alignment: .leading, spacing: 4) {
                    // Each line is shown with a leading bullet; the bullet is display-only and stripped on the way back.
                    TextField("Notes", text: Binding(get: { entry.notes.map { "· " + $0 }.joined(separator: "\n") },
                                                     set: { entry.notes = $0.split(separator: "\n", omittingEmptySubsequences: false)
                                                         .map { $0.hasPrefix("· ") ? String($0.dropFirst(2)) : String($0) } }),
                              axis: .vertical)
                        .lineLimit(1...6)
                    Text("Option-Return adds a line").font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Duration") {
                if entry.isRunning {
                    Text(entry.duration.hm).monospacedDigit()
                } else {
                    // Steps land on the 5-minute grid; the start stays put.
                    Stepper(value: Binding(get: { entry.duration / 60 }, set: { entry.end = entry.start + ($0 / 5).rounded() * 300 }),
                            in: 5...1440, step: 5) { Text(entry.duration.hm).monospacedDigit() }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
        .formStyle(.columns)
        .padding()
        .frame(width: 280)
    }
}

private extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}
