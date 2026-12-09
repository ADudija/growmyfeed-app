import SwiftUI

/// Calendar answers three questions: what do I post next, is my week covered, and what is ready but has no day.
struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @State private var weekStart = CalendarView.startOfWeek(Date())
    /// Posts the last "Fill my week" placed, so it can be undone.
    @State private var lastFill: [String] = []

    static var calendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    static func startOfWeek(_ date: Date) -> Date { calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date }

    private var days: [Date] { (0..<7).compactMap { Self.calendar.date(byAdding: .day, value: $0, to: weekStart) } }
    private var unscheduled: [Draft] { model.approved.filter { $0.scheduled == nil } }
    private var isThisWeek: Bool { Self.calendar.isDate(weekStart, inSameDayAs: Self.startOfWeek(Date())) }

    private func planned(on day: Date) -> [Draft] {
        model.scopedDrafts
            .filter { $0.status == .approved || $0.status == .posted }
            .filter { d in d.scheduled.map { Self.calendar.isDate($0, inSameDayAs: day) } ?? false }
            .sorted { ($0.scheduled ?? .distantPast) < ($1.scheduled ?? .distantPast) }
    }

    /// Approved posts whose time passed more than an hour ago, oldest first.
    private var overdue: [Draft] {
        let cutoff = Date().addingTimeInterval(-3600)
        return model.approved.filter { ($0.scheduled ?? .distantFuture) < cutoff }.sorted { $0.scheduled! < $1.scheduled! }
    }

    /// The next approved post with a time (one that is due right now counts), not the overdue ones.
    private var upNext: Draft? {
        let cutoff = Date().addingTimeInterval(-3600)
        return model.approved.filter { ($0.scheduled ?? .distantPast) >= cutoff }.min { $0.scheduled! < $1.scheduled! }
    }

    /// Days of the shown week that are still ahead and have nothing planned.
    private var openDays: [Date] {
        let today = Self.calendar.startOfDay(for: Date())
        return days.filter { $0 >= today && planned(on: $0).isEmpty }
    }

    /// Best hour from recorded stats, else 18:00.
    private var bestHour: Int {
        let best = Insights.compute(model.scopedDrafts)
        guard best.hasPatterns, let top = best.byTime.max(by: { $0.averageViews < $1.averageViews }) else { return 18 }
        switch top.label.lowercased() { case "morning": return 9; case "afternoon": return 13; default: return 18 }
    }

    private var bestTimeNote: String {
        Insights.compute(model.scopedDrafts).hasPatterns
            ? "New plans are set for \(String(format: "%02d:00", bestHour)), your best time so far."
            : "New plans are set for 18:00 until you add your numbers in Results."
    }

    var body: some View {
        calendarBody.onAppear { model.refreshNotificationStatus() }
    }

    private var calendarBody: some View {
        VStack(spacing: 0) {
            PageHead(title: "Calendar", subtitle: subtitle) {
                HStack(spacing: Space.s) {
                    if !lastFill.isEmpty { ChipButton(title: "Undo fill") { undoFill() } }
                    Button("Fill my week") { fillWeek() }
                        .buttonStyle(.gmf(.primary))
                        .disabled(unscheduled.isEmpty || openDays.isEmpty)
                        .help(unscheduled.isEmpty ? "No ready posts without a day" : openDays.isEmpty ? "Every day ahead already has a post" : "Give each open day one ready post")
                }
            }
            if model.approved.isEmpty && model.posted.isEmpty {
                EmptyState(title: "Nothing to plan yet", text: "Swipe right on a post to keep it. Then give it a day here, or let Fill my week do it.",
                           button: model.waiting.isEmpty ? "Make posts with Magic" : "Start swiping") {
                    model.screen = model.waiting.isEmpty ? .ask : .swipe
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        if model.notificationsDenied { NotificationsOffNotice() }
                        if !overdue.isEmpty { OverdueRow(drafts: overdue) }
                        if let next = upNext { UpNextCard(draft: next).id(next.id) }
                        week
                        shelf
                    }
                    .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private var subtitle: String {
        let covered = days.filter { !planned(on: $0).isEmpty }.count
        return "\(covered) of 7 days planned \(isThisWeek ? "this week" : "that week") · GrowMyFeed reminds you, you post by hand."
    }

    // MARK: Week

    private var week: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Text(weekTitle).font(.gmfHeadline)
                Spacer()
                IconButton(symbol: "chevron.left", tip: "Previous week") { moveWeek(-1) }
                ChipButton(title: "This week") { weekStart = Self.startOfWeek(Date()) }.disabled(isThisWeek)
                IconButton(symbol: "chevron.right", tip: "Next week") { moveWeek(1) }
            }
            HStack(alignment: .top, spacing: Space.s) {
                ForEach(days, id: \.self) { day in
                    DayColumn(day: day, drafts: planned(on: day), ready: unscheduled, hour: bestHour)
                }
            }
            .frame(height: 300)
            Text(bestTimeNote).font(.gmfCaption).foregroundStyle(Brand.muted)
        }
    }

    private var weekTitle: String {
        let end = Self.calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        return "\(weekStart.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func moveWeek(_ n: Int) {
        withAnimation(.easeOut(duration: 0.2)) {
            weekStart = Self.calendar.date(byAdding: .weekOfYear, value: n, to: weekStart) ?? weekStart
        }
        lastFill = []
    }

    // MARK: Shelf

    private var shelf: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Eyebrow("Ready, no day yet")
                Text("\(unscheduled.count)").font(.gmfCaption).foregroundStyle(Brand.muted)
                Spacer()
                if !unscheduled.isEmpty { Text("Drag onto a day, or click for a time").font(.gmfCaption).foregroundStyle(Brand.muted) }
            }
            if unscheduled.isEmpty {
                HStack(spacing: Space.m) {
                    AnimatedMark(size: 26)
                    Text(openDays.isEmpty ? "Every ready post has a day." : "\(openDays.count) day\(openDays.count == 1 ? "" : "s") ahead \(openDays.count == 1 ? "has" : "have") nothing planned.")
                        .font(.gmfBody)
                    Spacer()
                    if !model.waiting.isEmpty {
                        Button("Swipe \(model.waiting.count) posts") { model.screen = .swipe }.buttonStyle(.gmf(.secondary))
                    }
                    Button("Make posts with Magic") {
                        model.askPrompt = "Make \(max(openDays.count, 3)) posts for my feed."
                        model.screen = .ask
                    }.buttonStyle(.gmf(.primary))
                }
                .card()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.m) {
                        ForEach(unscheduled) { ShelfCard(draft: $0) }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
            }
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.line))
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { if let d = model.draft(id), d.status == .approved { model.schedule(d, at: nil) } }
            return !ids.isEmpty
        }
    }

    // MARK: Fill

    /// A time on `day` that is not in the past: today after the hour has gone gets the next full hour.
    static func futureSlot(hour: Int, minute: Int, on day: Date) -> Date? {
        guard let when = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return nil }
        guard when < Date(), calendar.isDateInToday(day) else { return when }
        if let soon = calendar.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime),
           calendar.isDate(soon, inSameDayAs: day) { return soon }
        return when
    }

    private func fillWeek() {
        var ready = unscheduled.sorted { $0.created < $1.created }
        var placed: [String] = []
        for day in openDays {
            guard !ready.isEmpty else { break }
            guard var when = Self.calendar.date(bySettingHour: bestHour, minute: 0, second: 0, of: day) else { continue }
            if when < Date() {
                // Today, best time already gone: the next full hour, unless the day is nearly over.
                guard let soon = Self.calendar.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime),
                      Self.calendar.isDate(soon, inSameDayAs: day), Self.calendar.component(.hour, from: soon) <= 22 else { continue }
                when = soon
            }
            let d = ready.removeFirst()
            model.schedule(d, at: when)
            placed.append(d.id)
        }
        withAnimation { lastFill = placed }
    }

    private func undoFill() {
        for id in lastFill { if let d = model.draft(id), d.status == .approved { model.schedule(d, at: nil) } }
        withAnimation { lastFill = [] }
    }
}

// MARK: - Up next

private struct UpNextCard: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    @State private var copied = false
    @State private var editing = false
    @State private var hover = false
    /// After "Post it now": ask whether it went out, so it does not stay due.
    @State private var askPosted = false

    private var when: Date { draft.scheduled ?? Date() }
    private var due: Bool { when <= Date() }

    var body: some View {
        HStack(alignment: .center, spacing: Space.xl) {
            ZStack {
                ForEach(Array(draft.slides.indices.prefix(3).reversed()), id: \.self) { i in
                    SlideFace(draft: draft, index: i, radius: 10)
                        .frame(width: 96)
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                        .rotationEffect(.degrees(Double(i) * (hover ? 7 : 4)), anchor: .bottom)
                        .offset(x: CGFloat(i) * (hover ? 26 : 14))
                }
            }
            .frame(width: 170, height: 180, alignment: .leading)
            .onHover { h in withAnimation(.spring(duration: 0.35)) { hover = h } }

            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Eyebrow(due ? "Due now" : "Up next", color: due ? Brand.amber : Brand.green)
                    Text(timeText).font(.gmfCaption).foregroundStyle(Brand.muted)
                }
                Text(draft.title).font(.gmfTitle).lineLimit(2)
                if !draft.caption.isEmpty {
                    Text(draft.caption).font(.gmfCallout).foregroundStyle(Brand.muted).lineLimit(2)
                }
                if draft.scheduleOptions?.offMac == true { OffMacBadge() }
                HStack(spacing: Space.s) {
                    Button { postNow() } label: {
                        Label(copied ? "Caption copied, slides in Finder" : "Post it now", systemImage: copied ? "checkmark" : "paperplane")
                    }
                    .buttonStyle(.gmf(.primary))
                    PostMenu(draft: draft)
                    Button("Mark posted") { withAnimation { model.markPosted(draft) } }.buttonStyle(.gmf(.secondary))
                    Button("Change time") { editing = true }.buttonStyle(.gmf(.plain))
                        .popover(isPresented: $editing) { PlanEditor(draft: draft, close: { editing = false }) }
                }
                .padding(.top, Space.xs)
                PostNotice()
                if askPosted {
                    HStack(spacing: Space.s) {
                        Image(systemName: "questionmark.circle").foregroundStyle(Brand.green)
                        Text("Posted it?").font(.gmfCallout.weight(.semibold))
                        Button("Mark posted") { withAnimation { model.markPosted(draft) } }.buttonStyle(.gmf(.primary))
                        Button("Not yet") { withAnimation { askPosted = false } }.buttonStyle(.gmf(.plain))
                    }
                    .padding(.top, Space.xs)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.xl)
        .background(
            RoundedRectangle(cornerRadius: Metric.cardRadius)
                .fill(LinearGradient(colors: [(due ? Brand.amber : Brand.green).opacity(0.12), Brand.paper], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(due ? Brand.amber.opacity(0.5) : Brand.line))
    }

    private var timeText: String {
        let day = Calendar.current.isDateInToday(when) ? "Today" : Calendar.current.isDateInTomorrow(when) ? "Tomorrow"
            : when.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        let rel = when.formatted(.relative(presentation: .named))
        return "\(day) at \(when.formatted(.dateTime.hour().minute())) · \(rel)"
    }

    private func postNow() {
        model.copyCaption(draft)
        model.showFolder(draft)
        // You are posting it now: the reminder would only nag.
        PostReminders.shared.remove(draft)
        withAnimation { copied = true; askPosted = true }
        Task { try? await Task.sleep(for: .seconds(4)); withAnimation { copied = false } }
    }
}

// MARK: - Day

private struct DayColumn: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let drafts: [Draft]
    let ready: [Draft]
    let hour: Int
    @State private var targeted = false
    @State private var hovering = false
    @State private var picking = false

    private var isToday: Bool { Calendar.current.isDateInToday(day) }
    private var isPast: Bool { day < Calendar.current.startOfDay(for: Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased()).font(.gmfCaption).tracking(1)
                    .foregroundStyle(isToday ? Brand.green : Brand.muted)
                Spacer(minLength: 0)
                if !drafts.isEmpty && !isPast && !ready.isEmpty {
                    Button { picking = true } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(hovering ? Brand.green : Brand.muted)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).onHover { hovering = $0 }
                    .help("Add another post to this day")
                    .popover(isPresented: $picking) { picker }
                }
                Text(day.formatted(.dateTime.day())).font(.gmfHeadline)
                    .foregroundStyle(isToday ? Brand.win : Brand.text)
                    .padding(.horizontal, isToday ? 7 : 0).padding(.vertical, isToday ? 1 : 0)
                    .background(Capsule().fill(isToday ? Brand.green : .clear))
            }
            ScrollView {
                VStack(spacing: Space.s) {
                    ForEach(drafts) { PlanTile(draft: $0) }
                    if drafts.isEmpty && !isPast { addSlot }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(targeted ? Brand.green.opacity(0.10) : Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(targeted ? Brand.green : isToday ? Brand.green.opacity(0.5) : Brand.line))
        .opacity(isPast && drafts.isEmpty ? 0.5 : 1)
        .dropDestination(for: String.self) { ids, _ in
            guard !isPast else { return false }
            for id in ids { if let d = model.draft(id), d.status == .approved { model.schedule(d, at: slot(for: d)) } }
            return !ids.isEmpty
        } isTargeted: { targeted = $0 }
    }

    /// An empty day: a dashed slot that offers the ready posts.
    private var addSlot: some View {
        Button { picking = true } label: {
            VStack(spacing: Space.xs) {
                Image(systemName: "plus").font(.system(size: 16, weight: .semibold))
                Text(targeted ? "Drop here" : ready.isEmpty ? "Open day" : "Add a post").font(.gmfCaption)
            }
            .foregroundStyle(hovering || targeted ? Brand.green : Brand.muted)
            .frame(maxWidth: .infinity).frame(height: 200)
            .background(RoundedRectangle(cornerRadius: 10).fill(hovering || targeted ? Brand.green.opacity(0.06) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hovering || targeted ? Brand.green : Brand.line, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(ready.isEmpty ? "Nothing ready to plan" : "Pick a ready post for this day")
        .popover(isPresented: $picking) { picker }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))).font(.gmfHeadline)
            if ready.isEmpty {
                Text("No ready posts without a day.").font(.gmfCallout).foregroundStyle(Brand.muted)
                Button("Make posts with Magic") { picking = false; model.screen = .ask }.buttonStyle(.gmf(.primary))
            } else {
                Text("You get a reminder at \(String(format: "%02d:00", hour)). You can change it after.").font(.gmfCaption).foregroundStyle(Brand.muted)
                ForEach(ready) { d in
                    Button {
                        model.schedule(d, at: slot(for: d)); picking = false
                    } label: {
                        HStack(spacing: Space.s) {
                            if !d.slides.isEmpty { SlideFace(draft: d, index: 0, radius: 5).frame(width: 28) }
                            Text(d.title).font(.gmfCallout.weight(.semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(Space.xs).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).hoverFill(radius: 8)
                }
            }
        }
        .padding(Space.l).frame(width: 280)
    }

    /// The dropped day, at the post's old time of day, or the best hour the first time.
    private func slot(for draft: Draft) -> Date? {
        let cal = Calendar.current
        let time = draft.scheduled.map { cal.dateComponents([.hour, .minute], from: $0) } ?? DateComponents(hour: hour, minute: 0)
        return CalendarView.futureSlot(hour: time.hour ?? hour, minute: time.minute ?? 0, on: day)
    }
}

/// A planned post inside a day: the first slide with its time and state on top.
private struct PlanTile: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    @State private var open = false
    @State private var scheduling = false
    @State private var hovering = false

    private var due: Bool { draft.status == .approved && (draft.scheduled.map { $0 < Date() } ?? false) }
    private var posted: Bool { draft.status == .posted }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                if draft.slides.isEmpty { RoundedRectangle(cornerRadius: 10).fill(Brand.soft).aspectRatio(9.0 / 16.0, contentMode: .fit) }
                else { SlideFace(draft: draft, index: 0, radius: 10) }
                if let when = draft.scheduled {
                    Text(when.formatted(.dateTime.hour().minute()))
                        .font(.gmfCaption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .padding(5)
                }
                if posted || due {
                    Image(systemName: posted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 15)).foregroundStyle(posted ? Brand.green : Brand.amber)
                        .background(Circle().fill(.black.opacity(0.4)))
                        .padding(5).frame(maxWidth: .infinity, alignment: .topTrailing)
                }
            }
            .saturation(posted ? 0.4 : 1)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(due ? Brand.amber : hovering ? Brand.green.opacity(0.7) : .clear, lineWidth: 1.5))
            Text(draft.title).font(.gmfCaption.weight(.semibold)).lineLimit(2).foregroundStyle(posted ? Brand.muted : Brand.text)
            if let line = ScheduleCopy.serverLine(draft) {
                Text(line).font(.gmfCaption).foregroundStyle(draft.serverState == "failed" ? Brand.amber : Brand.green).fixedSize(horizontal: false, vertical: true)
            } else if !posted, draft.scheduleOptions?.offMac == true {
                OffMacBadge(compact: true)
            }
        }
        .scaleEffect(hovering ? 1.03 : 1)
        .animation(.spring(duration: 0.25), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .draggable(draft.id) { SlideFace(draft: draft, index: 0, radius: 8).frame(width: 60) }
        .contextMenu { PlanActions(draft: draft, schedule: { scheduling = true }) }
        .popover(isPresented: $open) { PlanEditor(draft: draft, close: { open = false }, schedule: { open = false; scheduling = true }) }
        .sheet(isPresented: $scheduling) { ScheduleSheet(draft: draft) { scheduling = false } }
        .help(posted ? "Posted" : due ? "Due: post it, then mark it posted" : "Click to change the time")
    }
}

/// A ready post without a day, on the shelf.
private struct ShelfCard: View {
    let draft: Draft
    @State private var open = false
    @State private var scheduling = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: 4) {
                ForEach(Array(draft.slides.indices.prefix(3)), id: \.self) { SlideFace(draft: draft, index: $0, radius: 6).frame(width: 44) }
            }
            Text(draft.title).font(.gmfCallout.weight(.semibold)).lineLimit(1).frame(width: 140, alignment: .leading)
            Text("\(draft.slides.count) slides").font(.gmfCaption).foregroundStyle(Brand.muted)
        }
        .padding(Space.s)
        .background(RoundedRectangle(cornerRadius: 12).fill(hovering ? Brand.surface2 : Brand.surface1))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(hovering ? Brand.green.opacity(0.6) : Brand.line))
        .offset(y: hovering ? -2 : 0)
        .animation(.spring(duration: 0.25), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .draggable(draft.id) { SlideFace(draft: draft, index: 0, radius: 8).frame(width: 60) }
        .contextMenu { PlanActions(draft: draft, schedule: { scheduling = true }) }
        .popover(isPresented: $open) { PlanEditor(draft: draft, close: { open = false }, schedule: { open = false; scheduling = true }) }
        .sheet(isPresented: $scheduling) { ScheduleSheet(draft: draft) { scheduling = false } }
    }
}

private struct PlanActions: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    let schedule: () -> Void

    var body: some View {
        if draft.status == .approved { Button(draft.scheduled == nil ? "Schedule…" : "Edit schedule…", action: schedule) }
        if draft.scheduled != nil && draft.status == .approved { Button(draft.scheduleOptions?.offMac == true ? "Cancel schedule" : "Unschedule") { model.schedule(draft, at: nil) } }
        if draft.status == .approved { Button("Mark posted") { model.markPosted(draft) } }
        Button("Copy caption") { model.copyCaption(draft) }
        Button("Show folder") { model.showFolder(draft) }
    }
}

/// When a post goes out: day chips, time-of-day chips and a 15-minute nudge. No system date picker.
struct PlanEditor: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    let close: () -> Void
    var schedule: (() -> Void)?
    @State private var day: Date
    @State private var minutes: Int   // minutes after midnight
    /// The day chips show 7 days starting today plus 7 times this many.
    @State private var extraWeeks: Int

    private static let cal = Calendar.current
    private static let slots: [(String, String, Int)] = [
        ("Morning", "sunrise", 9 * 60), ("Midday", "sun.max", 12 * 60 + 30),
        ("Evening", "sunset", 18 * 60), ("Night", "moon.stars", 21 * 60),
    ]

    init(draft: Draft, close: @escaping () -> Void, schedule: (() -> Void)? = nil) {
        self.draft = draft
        self.close = close
        self.schedule = schedule
        let today = Self.cal.startOfDay(for: Date())
        if let planned = draft.scheduled, planned > Date() {
            _day = State(initialValue: Self.cal.startOfDay(for: planned))
            let c = Self.cal.dateComponents([.hour, .minute], from: planned)
            _minutes = State(initialValue: (c.hour ?? 18) * 60 + (c.minute ?? 0))
            let ahead = Self.cal.dateComponents([.day], from: today, to: planned).day ?? 0
            _extraWeeks = State(initialValue: max(0, ahead / 7))
        } else {
            // Not planned yet, or the time has passed: start from today, the evening or the next full hour.
            _day = State(initialValue: today)
            let nextHour = (Self.cal.component(.hour, from: Date()) + 1) * 60
            _minutes = State(initialValue: draft.scheduled == nil ? max(18 * 60, nextHour <= 23 * 60 ? nextHour : 18 * 60) : min(nextHour, 23 * 60 + 45))
            _extraWeeks = State(initialValue: 0)
        }
    }

    private var when: Date { Self.cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day }
    private var past: Bool { when < Date() }
    private var days: [Date] {
        let today = Self.cal.startOfDay(for: Date())
        let first = Self.cal.date(byAdding: .day, value: extraWeeks * 7, to: today) ?? today
        return (0..<7).compactMap { Self.cal.date(byAdding: .day, value: $0, to: first) }
    }
    private var bestMinutes: Int {
        let i = Insights.compute(model.scopedDrafts)
        guard i.hasPatterns, let top = i.byTime.max(by: { $0.averageViews < $1.averageViews }) else { return 18 * 60 }
        switch top.label.lowercased() { case "morning": return 9 * 60; case "afternoon": return 12 * 60 + 30; default: return 18 * 60 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            header
            if draft.status == .approved {
                section("Day") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(days, id: \.self) { d in dayChip(d) }
                        if extraWeeks > 0 { weekChip("Earlier", "chevron.left") { extraWeeks -= 1 } }
                        weekChip("Later…", "chevron.right") { extraWeeks += 1 }
                    }
                }
                section("Time") {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) { ForEach(Self.slots, id: \.2) { slotChip($0) } }
                        nudger
                    }
                }
                summary
                if model.notificationsDenied { NotificationsOffNotice() }
                HStack(spacing: Space.s) {
                    Button { model.schedule(draft, at: when); close() } label: {
                        Text(draft.scheduled == nil ? "Schedule" : "Save time").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.gmf(.primary))
                    Button("Mark posted") { model.markPosted(draft); close() }.buttonStyle(.gmf(.secondary))
                }
            } else {
                Text("Posted. Add its numbers in Results so you and your agent can see what works.").font(.gmfCallout).foregroundStyle(Brand.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Results") { model.screen = .learn; close() }.buttonStyle(.gmf(.primary))
            }
            Divider().overlay(Brand.line)
            HStack(spacing: Space.m) {
                Button { model.copyCaption(draft) } label: { Label("Copy caption", systemImage: "doc.on.doc") }.buttonStyle(.gmf(.plain))
                Button { model.showFolder(draft) } label: { Label("Slides", systemImage: "folder") }.buttonStyle(.gmf(.plain))
                Spacer()
                if let schedule, draft.status == .approved {
                    Button("Schedule…", action: schedule).buttonStyle(.plain).font(.gmfCallout).foregroundStyle(Brand.green)
                }
                if draft.scheduled != nil && draft.status == .approved {
                    Button(draft.scheduleOptions?.offMac == true ? "Cancel" : "Unschedule") { model.schedule(draft, at: nil); close() }.buttonStyle(.plain)
                        .font(.gmfCallout).foregroundStyle(Brand.coral)
                }
            }
        }
        .padding(Space.l)
        .frame(width: 360)
        .background(Brand.win)
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            if !draft.slides.isEmpty { SlideFace(draft: draft, index: 0, radius: 7).frame(width: 40) }
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(draft.status == .posted ? "Posted" : draft.scheduled == nil ? "Plan this post" : "Change time",
                        color: draft.status == .posted ? Brand.green : Brand.muted)
                Text(draft.title).font(.gmfHeadline).lineLimit(2)
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) { Eyebrow(title); content() }
    }

    private func dayChip(_ d: Date) -> some View {
        let on = Self.cal.isDate(d, inSameDayAs: day)
        let label = Self.cal.isDateInToday(d) ? "Today" : Self.cal.isDateInTomorrow(d) ? "Tmrw" : d.formatted(.dateTime.weekday(.abbreviated))
        return Button { withAnimation(.snappy(duration: 0.2)) { day = d } } label: {
            VStack(spacing: 1) {
                Text(label).font(.gmfCaption.weight(.semibold))
                Text(d.formatted(.dateTime.day())).font(.gmfHeadline)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .foregroundStyle(on ? Brand.win : Brand.text)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Brand.green : Brand.surface1))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? .clear : Brand.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func weekChip(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { action() } } label: {
            VStack(spacing: 1) {
                Image(systemName: symbol).font(.gmfCaption.weight(.semibold))
                Text(title).font(.gmfCaption.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6).frame(minHeight: 46)
            .foregroundStyle(Brand.muted)
            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Brand.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title == "Later…" ? "Show the next 7 days" : "Show the 7 days before")
    }

    private func slotChip(_ slot: (String, String, Int)) -> some View {
        let on = minutes == slot.2
        let best = slot.2 == bestMinutes
        return Button { withAnimation(.snappy(duration: 0.2)) { minutes = slot.2 } } label: {
            VStack(spacing: 2) {
                Image(systemName: slot.1).font(.system(size: 13))
                Text(slot.0).font(.gmfCaption.weight(.semibold))
                Text(String(format: "%02d:%02d", slot.2 / 60, slot.2 % 60)).font(.gmfCaption).opacity(0.75)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .foregroundStyle(on ? Brand.win : Brand.text)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Brand.green : Brand.surface1))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? .clear : best ? Brand.green.opacity(0.6) : Brand.line))
            .overlay(alignment: .topTrailing) {
                if best { Text("best").font(.system(size: 9, weight: .bold)).foregroundStyle(on ? Brand.win : Brand.green).padding(4) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var nudger: some View {
        HStack(spacing: Space.s) {
            IconButton(symbol: "minus", tip: "15 minutes earlier") { minutes = max(0, minutes - 15) }
            Text(String(format: "%02d:%02d", minutes / 60, minutes % 60))
                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(maxWidth: .infinity)
                .contentTransition(.numericText())
                .animation(.snappy, value: minutes)
            IconButton(symbol: "plus", tip: "15 minutes later") { minutes = min(23 * 60 + 45, minutes + 15) }
        }
        .padding(.horizontal, Space.s).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface1))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.line))
    }

    private var summary: some View {
        HStack(spacing: Space.s) {
            Image(systemName: past ? "exclamationmark.circle.fill" : "bell.fill")
                .foregroundStyle(past ? Brand.amber : Brand.green)
            Text(past ? "That time has passed. You'll get a reminder right away."
                      : "Reminder \(when.formatted(.dateTime.weekday(.wide).hour().minute())) · \(when.formatted(.relative(presentation: .named)))")
                .font(.gmfCallout).foregroundStyle(past ? Brand.amber : Brand.muted)
            Spacer(minLength: 0)
        }
    }
}

/// "Notifications are off · Open System Settings", shown wherever a reminder is promised.
struct NotificationsOffNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "bell.slash.fill").foregroundStyle(Brand.amber)
            Text("Notifications are off ·").font(.gmfCallout).foregroundStyle(Brand.amber)
            Button("Open System Settings") { model.openNotificationSettings() }
                .buttonStyle(.plain).font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.green)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.refreshNotificationStatus() }
    }
}

/// Approved posts whose time went by: post them or pick a new time.
private struct OverdueRow: View {
    @Environment(AppModel.self) private var model
    let drafts: [Draft]
    @State private var editing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Eyebrow("Overdue", color: Brand.amber)
                Text("\(drafts.count)").font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            ForEach(drafts) { d in
                HStack(spacing: Space.m) {
                    if !d.slides.isEmpty { SlideFace(draft: d, index: 0, radius: 6).frame(width: 34) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.title).font(.gmfBody.weight(.semibold)).lineLimit(1)
                        if let when = d.scheduled {
                            Text("Was planned for \(when.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).hour().minute()))")
                                .font(.gmfCaption).foregroundStyle(Brand.amber)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Mark posted") { withAnimation { model.markPosted(d) } }.buttonStyle(.gmf(.secondary))
                    Button("Reschedule") { editing = d.id }.buttonStyle(.gmf(.primary))
                        .popover(isPresented: Binding(get: { editing == d.id }, set: { if !$0 { editing = nil } })) {
                            PlanEditor(draft: d, close: { editing = nil })
                        }
                }
            }
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.amber.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.amber.opacity(0.4)))
    }
}
