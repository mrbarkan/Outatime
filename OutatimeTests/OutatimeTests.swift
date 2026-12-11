import Foundation
import Testing
@testable import Outatime

nonisolated struct OutatimeTests {
    let cal = Calendar.current
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 3))!

    func at(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: s, of: day)! }

    @Test func templateRoundTrip() {
        let entries = [Entry(activity: .work, start: at(9), end: at(12, 30), notes: ["acme"]),
                       Entry(activity: .lunch, start: at(12, 30), end: at(13, 15))]
        let t = DayTemplate(name: "Normal", entries: entries)
        let other = cal.date(byAdding: .day, value: -10, to: day)!
        let applied = t.entries(on: other)
        #expect(applied.count == 2)
        #expect(applied[0].notes == ["acme"])
        #expect(applied[0].duration == 3.5 * 3600)
        #expect(cal.isDate(applied[1].start, inSameDayAs: other))
        #expect(cal.component(.hour, from: applied[1].start) == 12)
    }

    @Test func dailyCSV() {
        let entries = [Entry(activity: .work, start: at(9), end: at(17), notes: ["a, \"b\""]),
                       Entry(activity: .extra, start: at(20), end: at(21, 30))]
        let csv = CSV.daily(entries, month: day, target: Target(seconds: 8 * 3600, since: day), now: at(22))
        let lines = csv.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[1] == "2026-09-03,8.00,0.00,0.00,1.50,0.00,0.00,+1.50,\"a, \"\"b\"\"\",0.00")
        #expect(lines[2] == "Total,8.00,0.00,0.00,1.50,0.00,0.00,+1.50,,0.00")
    }

    /// A slash in an export name (the en_BR month "09/2026") lands on disk as a colon and Excel can't open the file.
    @Test func exportNameIsFileSafe() {
        #expect(exportName(day, ".xlsx") == "Outatime 2026-09.xlsx")
    }

    @Test func monthReportWorkbook() {
        #expect(Zip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(XLSX.serial(at(12)) == 46268.5)
        let entries = [Entry(activity: .work, start: at(9), end: at(17), notes: ["R&D <q>"]),
                       Entry(activity: .outOfOffice, start: at(17), end: at(18))]
        let data = Report.month(entries, month: day, target: Target(seconds: 8 * 3600, since: day), now: at(22))
        #expect(data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#"<c r="K2" s="5"><v>1.0</v></c>"#))  // balance: 9h worked, 8h owed
        #expect(text.contains(#"<f>SUBTOTAL(109,tblDays[Balance])</f><v>1.0</v>"#))
        #expect(text.contains(#"name="tblDays" displayName="tblDays" ref="A1:L3" totalsRowCount="1""#))
        #expect(text.contains("R&amp;D &lt;q&gt;"))
        #expect(text.contains(">Out of Office<"))
        #expect(!text.contains("Dashboard"))
    }

    /// The master holds the same tables (no totals row, so pasted month rows extend them) behind a dashboard.
    @Test func masterWorkbook() {
        let start = cal.date(byAdding: .day, value: -1, to: day)!  // Wednesday: owes 8h, nothing logged
        let entries = [Entry(activity: .work, start: at(9), end: at(18))]
        let data = Report.master(entries, target: Target(seconds: 8 * 3600, since: start), now: at(22))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#"<sheet name="Dashboard" sheetId="1""#))
        #expect(text.contains(#"name="tblDays" displayName="tblDays" ref="A1:L3" totalsRowShown="0""#))
        #expect(text.contains("<f>SUM(tblDays[Balance])+SUM(tblBank[Hours])</f><v>-7.0</v>"))  // +1 today, -8 yesterday
        #expect(text.contains(#"<f>COUNTIF(tblDays[Worked],&quot;&gt;0&quot;)</f><v>1.0</v>"#))
        #expect(text.contains("<c:f>Dashboard!$C$38:"))
    }

    /// Thu 3 +1h, Fri 4 off (today, 20:00), 32h carried in: the workbook's bank is the app's.
    @Test func masterWorkbookCountsTheBank() {
        let off = [TimeOff(start: "2026-09-04", end: "2026-09-04", note: "Dentist")]
        var target = Target(seconds: 8 * 3600, since: day)
        target.book(off)
        let entries = [Entry(activity: .work, start: at(9), end: at(18))]
        let carried = [Carried(date: "2026-08-31", hours: 32, note: "Jan–Aug")]
        let now = d(4) + 20 * 3600
        let text = String(decoding: Report.master(entries, target: target, timeOff: off, carried: carried, now: now), as: UTF8.self)
        #expect(text.contains("<f>SUM(tblDays[Balance])+SUM(tblBank[Hours])</f><v>25.0</v>"))
        #expect(text.contains(#"name="tblBank""#) && text.contains(">Dentist<") && text.contains(">Carried<"))
        #expect(Store.bank(entries, carried: carried, target: target, since: day, now: now).balance == 25 * 3600)
        // A day off with nothing logged still gets a Summary row, with its Time Off.
        let month = String(decoding: Report.month(entries, month: day, target: target, now: now), as: UTF8.self)
        #expect(month.contains(#"ref="A1:L4""#))
    }

    /// The store must read back what it wrote, or every relaunch silently starts empty and overwrites the file.
    @Test @MainActor func storeRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        store.start(.work)
        store.addNote("hello")
        let reloaded = Store(url: url)
        #expect(reloaded.entries.count == 1)
        #expect(reloaded.entries.first?.notes == ["hello"])
        #expect(reloaded.running != nil)
    }

    @Test @MainActor func noteLandsOnLastEntryAfterStop() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        store.start(.work)
        store.stop()
        store.addNote("late note")
        #expect(store.entries.first?.notes == ["late note"])
    }

    @Test func blockDragSnapping() {
        let magnet = 4.0 / 56 * 3600
        let start = cal.startOfDay(for: day)
        // Tracked back to back: a few ms apart, still one shared border.
        let a = Entry(activity: .work, start: at(9), end: at(10).addingTimeInterval(-0.004))
        let b = Entry(activity: .break, start: at(10), end: at(11, 3).addingTimeInterval(27))
        #expect(BlockDrag.neighbour(of: b, .start, in: [a])?.id == a.id)

        // With ⌥ a shared border can be nudged one grid step; the neighbour's own edge must not pull it back.
        let nudged = BlockDrag.drag(b, .start, by: 200, others: [a], dayStart: start, magnet: magnet, drop: true, together: true)
        #expect(nudged.start == at(10, 5))
        // Resizing the top leaves an off-grid bottom alone.
        #expect(nudged.end == b.end)

        // Moving onto a block below: the end sticks to its start, and dropping keeps it there.
        let c = Entry(activity: .lunch, start: at(12), end: at(13))
        let moved = BlockDrag.drag(b, .move, by: 55 * 60, others: [c], dayStart: start, magnet: magnet, drop: true)
        #expect(moved.end == at(12))
        #expect(moved.duration == b.duration)
    }

    /// A plain drag moves only the grabbed block: touching blocks come apart, and no resize runs into a neighbour.
    @Test func blockDragDetaches() {
        let magnet = 4.0 / 56 * 3600
        let start = cal.startOfDay(for: day)
        let a = Entry(activity: .work, start: at(9), end: at(10))
        let b = Entry(activity: .break, start: at(10), end: at(10, 30))
        let c = Entry(activity: .lunch, start: at(12), end: at(13))
        let apart = BlockDrag.drag(b, .start, by: 600, others: [a, c], dayStart: start, magnet: magnet, drop: true)
        #expect(apart.start == at(10, 10) && apart.end == at(10, 30))
        // Up past its neighbour's end: stops there instead of overlapping (⌥ would push the neighbour instead).
        #expect(BlockDrag.drag(b, .start, by: -1800, others: [a, c], dayStart: start, magnet: magnet, drop: true).start == at(10))
        #expect(BlockDrag.drag(b, .start, by: -1800, others: [a, c], dayStart: start, magnet: magnet, drop: true, together: true).start == at(9, 30))
        // Down across a gap into the next block: stops at its start.
        #expect(BlockDrag.drag(b, .end, by: 3 * 3600, others: [a, c], dayStart: start, magnet: magnet, drop: true).end == at(12))
        #expect(BlockDrag.drag(a, .end, by: 900, others: [b, c], dayStart: start, magnet: magnet, drop: true).end == at(10))
    }

    @Test func breakCountsAsWork() {
        #expect([Activity.work: 3600.0, .break: 600, .lunch: 1800, .extra: 300].worked() == 4500)
        #expect([Activity.work: 3600.0, .break: 600, .lunch: 1800].worked(excluding: "break") == 5400)
    }

    /// Thu 3 – Wed 9 Sep against 8h: Thu 9h (+1), Fri forgotten (−8), a day off Mon 7 (0), Sat worked 2h (+2, weekends owe
    /// nothing), and today (Tue 8) only 3h so far — in progress, so no shortfall yet.
    @Test func periodBalance() {
        func on(_ d: Int, _ h: Double) -> Entry {
            let start = cal.date(from: DateComponents(year: 2026, month: 9, day: d, hour: 9))!
            return Entry(activity: .work, start: start, end: start + h * 3600)
        }
        let entries = [on(3, 9), on(5, 2), on(8, 3), Entry(activity: .lunch, start: at(18), end: at(19))]
        let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 8, hour: 14))!
        let target = Target(seconds: 8 * 3600, daysOff: ["2026-09-07"], since: day)
        let week = DateInterval(start: day, end: cal.date(byAdding: .day, value: 7, to: day)!)
        let b = Store.balance(entries, in: week, target: target, now: now)
        #expect(b.worked == 14 * 3600)
        #expect(b.balance == -5 * 3600)
        // Nothing is owed before tracking began.
        #expect(target.owed(on: cal.date(byAdding: .day, value: -1, to: day)!, now: now) == 0)
    }

    func d(_ day: Int, _ month: Int = 9) -> Date { cal.date(from: DateComponents(year: 2026, month: month, day: day))! }

    /// Thu 3 Sep a full day off; Fri 4 – Mon 7 4h a day, the weekend free and Mon a holiday; 10h asks for more than a day.
    @Test func timeOffLowersWhatADayOwes() {
        var t = Target(seconds: 8 * 3600, daysOff: ["2026-09-07"], since: day)
        t.book([TimeOff(start: "2026-09-03", end: "2026-09-03"), TimeOff(start: "2026-09-04", end: "2026-09-07", hours: 4),
                TimeOff(start: "2026-09-08", end: "2026-09-08", hours: 10)])
        #expect(t.booked == ["2026-09-03": 8 * 3600, "2026-09-04": 4 * 3600, "2026-09-08": 8 * 3600])
        #expect(t.scheduled(on: day) == 0)
        #expect(t.scheduled(on: d(4)) == 4 * 3600)
        #expect(t.scheduled(on: d(9)) == 8 * 3600)
        #expect(t.cost(of: TimeOff(start: "2026-09-04", end: "2026-09-07", hours: 4)) == 4 * 3600)
        // Overlapping records never take more than a day.
        t.book([TimeOff(start: "2026-09-04", end: "2026-09-04", hours: 6)])
        #expect(t.booked["2026-09-04"] == 8 * 3600.0)
        // Before tracking began costs nothing.
        #expect(t.cost(of: TimeOff(start: "2026-09-01", end: "2026-09-01")) == 0)
    }

    /// Day keys are Gregorian whatever calendar the user picked: Buddhist 2569 is 2026.
    @Test func dayKeyReadsGregorianInAnyCalendar() {
        var buddhist = Calendar(identifier: .buddhist), gregorian = Calendar(identifier: .gregorian)
        buddhist.timeZone = .current; gregorian.timeZone = .current
        let date = buddhist.date(from: DateComponents(year: 2569, month: 10, day: 12))!
        #expect(date.dayKey == "2026-10-12")
        #expect(Date(dayKey: "2026-10-12") == date)
        #expect(Date(dayKey: "2026-10-12") == gregorian.date(from: DateComponents(year: 2026, month: 10, day: 12)))
        #expect(Date.days(from: "2026-12-30", to: "2027-01-02").map(\.dayKey) == ["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02"])
    }

    /// Thu 3 worked 9h (+1), Fri 4 off from the bank, Mon 7 worked 8h, now Tue 8 14:00 with nothing yet; Thu 10 booked
    /// ahead. Carried: +32h dated 31 Aug, before tracking began, and +10h on Mon 7.
    @Test func bankCountsTimeOffAndCarriedHours() {
        let entries = [Entry(activity: .work, start: at(9), end: at(18)),
                       Entry(activity: .work, start: d(7) + 9 * 3600, end: d(7) + 17 * 3600)]
        var target = Target(seconds: 8 * 3600, since: day)
        target.book([TimeOff(start: "2026-09-04", end: "2026-09-04"), TimeOff(start: "2026-09-10", end: "2026-09-10")])
        let carried = [Carried(date: "2026-08-31", hours: 32), Carried(date: "2026-09-07", hours: 10)]
        let now = d(8) + 14 * 3600
        // A: the bank starts when tracking began, so every carried record counts: +1 − 16 + 42.
        let a = Store.bank(entries, carried: carried, target: target, since: day, now: now)
        #expect(a.balance == 27 * 3600 && a.bookedAhead == 8 * 3600 && a.worked == 17 * 3600)
        // B: moved later, to Fri 4: Thu's surplus and the August hours drop out: 0 − 16 + 10.
        #expect(Store.bank(entries, carried: carried, target: target, since: d(4), now: now).balance == -6 * 3600)
    }

    /// Thu 3 Sep 9h of Work and 2h of Extra, Fri 4 8h of Work and 2h of Extra; 1.5× from Fri on.
    @Test func extraCountsAtItsRate() {
        let entries = [Entry(activity: .work, start: at(9), end: at(18)), Entry(activity: .extra, start: at(20), end: at(22)),
                       Entry(activity: .work, start: d(4) + 9 * 3600, end: d(4) + 17 * 3600),
                       Entry(activity: .extra, start: d(4) + 20 * 3600, end: d(4) + 22 * 3600)]
        let target = Target(seconds: 8 * 3600, since: day, extraRates: [HourRate(since: "2026-09-04", rate: 1.5)])
        let now = d(5) + 12 * 3600
        #expect(target.extraRates.rate(on: day) == 1 && target.extraRates.rate(on: d(4)) == 1.5 && target.extraRates.rate(on: d(30)) == 1.5)
        // Worked stays as worked; the balance counts Fri's Extra as 3h: +3 on Thu, +3 on Fri.
        let b = Store.balance(entries, in: DateInterval(start: day, end: now), target: target, now: now)
        #expect(b.worked == 21 * 3600 && b.balance == 6 * 3600)
        #expect(Store.bank(entries, carried: [], target: target, since: day, now: now).balance == 6 * 3600)
        let days = DaySummary.days([day, d(4)], entries, target: target, now: now)
        #expect(days.map(\.worked) == [11 * 3600, 10 * 3600] && days.map(\.balance) == [3 * 3600, 3 * 3600])
        // From the start, Thu's Extra counts 1.5× too.
        var all = target
        all.extraRates = [HourRate(rate: 1.5)]
        #expect(Store.balance(entries, in: DateInterval(start: day, end: now), target: all, now: now).balance == 7 * 3600)
    }

    @Test @MainActor func extraRateStartsTodayUntilAppliedToAll() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        #expect(store.extraRates.current == 1 && store.extraRates.coversAll)
        store.extraRates = store.extraRates.starting(1.5, now: d(4))
        store.extraRates = store.extraRates.starting(2, now: d(4))  // the same day: a correction
        #expect(store.extraRates == [HourRate(since: "2026-09-04", rate: 2)] && !store.extraRates.coversAll)
        store.extraRates = store.extraRates.starting(1.25, now: d(10))
        store.extraRates = store.extraRates.starting(1.25, now: d(11))  // unchanged: no new rate
        #expect(store.extraRates.map(\.rate) == [2, 1.25] && store.extraRates.current == 1.25)
        #expect(store.target(hours: 8, excluded: "").extraRates.rate(on: d(8)) == 2)
        store.extraRates = store.extraRates.appliedToAll
        #expect(store.extraRates == [HourRate(rate: 1.25)] && store.extraRates.coversAll)
        #expect(Store(url: url).extraRates == store.extraRates)
        // Back to 1× from the start: nothing to store.
        store.extraRates = store.extraRates.starting(1, now: d(12))
        store.extraRates = store.extraRates.appliedToAll
        #expect(store.extraRates.isEmpty)
    }

    /// Thu 3 Sep and Fri 4: 8h of Work and 2h of Travel each; 0.5× from Fri on.
    @Test func travelCountsAtItsRate() {
        let entries = [Entry(activity: .work, start: at(9), end: at(17)), Entry(activity: .travel, start: at(18), end: at(20)),
                       Entry(activity: .work, start: d(4) + 9 * 3600, end: d(4) + 17 * 3600),
                       Entry(activity: .travel, start: d(4) + 18 * 3600, end: d(4) + 20 * 3600)]
        var target = Target(seconds: 8 * 3600, since: day, travelRates: [HourRate(since: "2026-09-04", rate: 0.5)])
        let now = d(5) + 12 * 3600
        // Worked stays as worked; the balance counts Fri's Travel as 1h: +2 on Thu, +1 on Fri.
        let b = Store.balance(entries, in: DateInterval(start: day, end: now), target: target, now: now)
        #expect(b.worked == 20 * 3600 && b.balance == 3 * 3600)
        #expect(Store.bank(entries, carried: [], target: target, since: day, now: now).balance == 3 * 3600)
        // Left out of the target, Travel adds nothing, whatever its rate.
        target.excluded = "travel"
        #expect(Store.balance(entries, in: DateInterval(start: day, end: now), target: target, now: now).balance == 0)
    }

    @Test @MainActor func travelRatesPersist() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        store.travelRates = store.travelRates.starting(0.5, now: d(4))
        #expect(Store(url: url).travelRates == [HourRate(since: "2026-09-04", rate: 0.5)])
        #expect(store.target(hours: 8, excluded: "").travelRates.rate(on: d(8)) == 0.5)
    }

    @Test @MainActor func bankRecordsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        #expect(store.timeOff.isEmpty && store.carried.isEmpty)
        store.timeOff = [TimeOff(start: "2026-12-24", end: "2027-01-01", note: "Holidays"), TimeOff(start: "2026-09-04", end: "2026-09-04", hours: 4)]
        store.carried = [Carried(date: "2026-08-31", hours: -8.5, note: "Paid out")]
        let reloaded = Store(url: url)
        #expect(reloaded.timeOff == store.timeOff && reloaded.carried == store.carried)
        let json = try String(contentsOf: url, encoding: .utf8)
        #expect(json.contains("\"carried\" : [") && json.contains("\"timeOff\" : ["))
        #expect(json.components(separatedBy: "\"hours\"").count == 3)  // the full-day record leaves hours out
    }

    /// Windows checks it writes its Mac fixture back; this checks the fixture is exactly what the Mac writes.
    @Test @MainActor func fixtureMatchesWhatTheMacWrites() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../windows/tests/Outatime.Tests/fixtures/mac-data.json")
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: url)
        let store = Store(url: url)
        #expect(store.timeOff.count == 2 && store.carried.count == 1)
        #expect(store.extraRates == [HourRate(rate: 1.25), HourRate(since: "2026-09-04", rate: 2)])
        #expect(store.travelRates == [HourRate(since: "2026-09-04", rate: 0.5)])
        #expect(store.objectives[0].used == 3600 && store.objectives[0].celebrated == true)
        store.daysOff = store.daysOff
        // The fixture ends in a newline, as text files do; JSONEncoder doesn't write one.
        let expected = try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .newlines)
        #expect(try String(contentsOf: url, encoding: .utf8) == expected)
    }

    @Test @MainActor func holidaysGroupIntoRanges() {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        store.daysOff = ["2026-09-07"]
        store.setHoliday(from: d(24), to: d(26))
        #expect(store.holidays == [d(24)...d(26), d(7)...d(7)])
        store.setHoliday(from: d(24), to: d(25), replacing: d(24)...d(26))
        #expect(store.daysOff == ["2026-09-07", "2026-09-24", "2026-09-25"])
        store.removeHoliday(d(7)...d(7))
        #expect(store.daysOff == ["2026-09-24", "2026-09-25"])
    }

    /// Thu 3 – Wed 9 Sep: Thu has a block until 11:00, Mon 7 is a holiday, Tue 8 a full day off.
    @Test @MainActor func loggingTravelFillsWorkdays() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        let acme = try #require(store.addProfile("Acme"))
        store.entries = [Entry(activity: .work, start: at(9), end: at(11))]
        store.daysOff = ["2026-09-07"]
        store.timeOff = [TimeOff(start: "2026-09-08", end: "2026-09-08")]
        let target = store.target(hours: 8, excluded: Activity.defaultExcluded)
        store.log(.travel, from: day, to: d(9), hours: 6, profile: acme, target: target, usualStart: 8 * 60 + 30)
        let travel = store.entries.filter { $0.activity == .travel }.sorted { $0.start < $1.start }
        #expect(travel.map(\.start.dayKey) == ["2026-09-03", "2026-09-04", "2026-09-09"])
        #expect(travel[0].start == at(11) && travel[0].duration == 6 * 3600)  // after the day's last block
        #expect(travel[1].start == d(4) + 8.5 * 3600)  // usual start on an empty day
        #expect(travel.allSatisfy { $0.profile == acme })
        // Out of Office never has a client; a block that would run past midnight stops there.
        store.log(.outOfOffice, from: d(10), to: d(10), hours: 8, profile: acme, target: target, usualStart: 20 * 60)
        let ooo = try #require(store.entries.first { $0.activity == .outOfOffice })
        #expect(ooo.profile == nil && ooo.duration == 4 * 3600)
        // No usual start yet: 9:00.
        store.log(.outOfOffice, from: d(11), to: d(11), hours: 1, profile: nil, target: target, usualStart: nil)
        #expect(store.entries.contains { $0.activity == .outOfOffice && $0.start == d(11) + 9 * 3600 })
    }

    @Test @MainActor func timerRollsOverAtMidnight() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        store.entries = [Entry(activity: .work, start: at(17))]
        let nextMorning = cal.date(byAdding: .hour, value: 16, to: at(17))!  // 09:00 the next day
        store.rollOver(now: nextMorning)
        #expect(store.entries.count == 2)
        #expect(store.entries[0].end == cal.startOfDay(for: nextMorning))
        #expect(store.running?.start == cal.startOfDay(for: nextMorning))
        #expect(store.runningSince == at(17))
    }

    /// Double-clicking inside a work block cuts a break in; adding in a gap stops at the next block.
    @Test @MainActor func insertCutsAndFills() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        store.entries = [Entry(activity: .work, start: at(9), end: at(12)), Entry(activity: .lunch, start: at(13), end: at(14))]
        store.insert(.break, at: at(10), length: 900)
        let work = store.entries.filter { $0.activity == .work }.sorted { $0.start < $1.start }
        #expect(work.map(\.start) == [at(9), at(10, 15)])
        #expect(work.map(\.end) == [at(10), at(12)])
        store.insert(.work, at: at(12, 30), length: 3600)
        #expect(store.entries.last?.end == at(13))
    }

    /// Undo in the Logbook puts back only the blocks the step touched: a timer started from the menu since then stays.
    @Test @MainActor func undoRestoresOnlyWhatTheStepTouched() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let undo = UndoManager()
        undo.groupsByEvent = false  // no run loop turns here to close the groups
        let a = Entry(activity: .work, start: at(9), end: at(12)), b = Entry(activity: .lunch, start: at(12), end: at(13))
        store.entries = [a, b]

        undo.beginUndoGrouping()
        store.undoable(undo) { store.delete([a.id]); store.setActivity([b.id], .break) }
        undo.endUndoGrouping()
        store.start(.work)  // not a Logbook step
        #expect(undo.canUndo)

        undo.undo()
        #expect(Set(store.entries.filter { !$0.isRunning }) == [a, b])
        #expect(store.running != nil)

        undo.redo()
        #expect(store.entries.filter { !$0.isRunning }.map(\.activity) == [.break])
        #expect(store.running != nil)

        // An edit made in a block's popover is one step, recorded when it closes.
        let before = store.entries.first { !$0.isRunning }!
        store.binding(for: before).wrappedValue.notes = ["typed"]
        undo.beginUndoGrouping()
        store.record(undo, was: before)
        undo.endUndoGrouping()
        undo.undo()
        #expect(store.entries.first { $0.id == before.id }?.notes == [])
    }

    /// Work runs a focus round, Break a short one; the break after every 4th finished focus round is long.
    @Test func tomatoRounds() throws {
        let p = Pomodoro(focus: 25 * 60, shortBreak: 5 * 60, longBreak: 15 * 60)
        let on = at(9)
        var entries = [Entry(activity: .work, start: at(8, 50))]  // already working when the tomato went on
        var r = try #require(p.round(entries, since: on))
        #expect(r.phase == .focus && r.number == 1 && r.start == on && r.end == at(9, 25))

        entries[0].end = at(9, 25)
        entries.append(Entry(activity: .break, start: at(9, 25)))
        r = try #require(p.round(entries, since: on))
        #expect(r.phase == .shortBreak && r.end == at(9, 30))

        // A focus round cut short doesn't count.
        entries[1].end = at(9, 30)
        entries += [Entry(activity: .work, start: at(9, 30), end: at(9, 40)), Entry(activity: .lunch, start: at(9, 40))]
        #expect(p.round(entries, since: on) == nil)  // paused on another activity

        entries[3].end = at(10)
        for h in [10, 11, 12] { entries.append(Entry(activity: .work, start: at(h), end: at(h, 25))) }
        entries.append(Entry(activity: .break, start: at(12, 25)))
        r = try #require(p.round(entries, since: on))
        #expect(r.phase == .longBreak && r.end == at(12, 40))

        entries[entries.count - 1].end = at(12, 40)
        entries.append(Entry(activity: .work, start: at(12, 40)))
        #expect(p.round(entries, since: on)?.number == 5)
    }

    /// The switch to Extra at the daily target doesn't restart the focus round.
    @Test func tomatoRoundSpansExtra() throws {
        let p = Pomodoro()
        let entries = [Entry(activity: .work, start: at(16, 50), end: at(17)), Entry(activity: .extra, start: at(17))]
        let r = try #require(p.round(entries, since: at(16, 50)))
        #expect(r.phase == .focus && r.number == 1 && r.start == at(16, 50))
    }

    /// Work past the daily target is cut where the target was reached and carries on as Extra; lunch doesn't count.
    @Test @MainActor func workShiftsToExtraAtTarget() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let target = Target(seconds: 8 * 3600, since: at(0))
        store.entries = [Entry(activity: .work, start: at(9), end: at(12)), Entry(activity: .lunch, start: at(12), end: at(13)),
                         Entry(activity: .work, start: at(13), notes: ["acme"])]
        #expect(!store.shiftToExtra(target, now: at(17, 59)))
        #expect(store.shiftToExtra(target, now: at(18, 0, 30)))
        #expect(store.entries[2].end == at(18))
        #expect(store.running?.activity == .extra && store.running?.start == at(18) && store.running?.notes == ["acme"])
        #expect(!store.shiftToExtra(target, now: at(18, 1)))  // already Extra

        // Work started after the target is reached just becomes Extra.
        store.stop()
        store.entries.append(Entry(activity: .work, start: at(19)))
        #expect(store.shiftToExtra(target, now: at(19, 1)))
        #expect(store.running?.activity == .extra && store.running?.start == at(19))
    }

    @Test @MainActor func breakAndDaysOffAtTarget() {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let target = Target(seconds: 8 * 3600, since: at(0))
        store.entries = [Entry(activity: .work, start: at(9), end: at(16, 50)), Entry(activity: .break, start: at(16, 50))]
        #expect(!store.shiftToExtra(target, now: at(17, 30)))  // only Work switches
        #expect(store.running?.activity == .break)

        // A day off owes nothing: Work there is Extra from the start.
        let dayOff = Target(seconds: 8 * 3600, daysOff: [day.dayKey], since: at(0))
        store.entries = [Entry(activity: .work, start: at(10))]
        #expect(store.shiftToExtra(dayOff, now: at(10, 1)))
        #expect(store.entries.count == 1 && store.running?.activity == .extra && store.running?.start == at(10))
    }

    @Test func stretchReminders() {
        #expect(Stretch.reminders(activity: .work, since: at(9), every: 50, now: at(9, 49)) == 0)
        #expect(Stretch.reminders(activity: .work, since: at(9), every: 50, now: at(9, 50)) == 1)
        #expect(Stretch.reminders(activity: .extra, since: at(9), every: 50, now: at(10, 45)) == 2)
        #expect(Stretch.reminders(activity: .break, since: at(9), every: 50, now: at(11)) == 0)
        #expect(Stretch.reminders(activity: .work, since: at(9), every: 0, now: at(11)) == 0)
    }

    /// Files from before clients load as before; clients, the selection and each block's client survive a relaunch.
    @Test @MainActor func clientsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"entries":[{"id":"\#(UUID())","activity":"work","start":"2026-09-03T09:00:00Z","notes":[]}],"templates":[]}"#.utf8).write(to: url)
        let store = Store(url: url)
        #expect(store.entries.first?.profile == nil && store.profiles.isEmpty)
        let acme = try #require(store.addProfile("  Acme "))
        #expect(store.addProfile("  ") == nil)
        store.currentProfile = acme
        store.entries[0].profile = acme
        let reloaded = Store(url: url)
        #expect(reloaded.profiles.map(\.name) == ["Acme"])
        #expect(reloaded.currentProfile == acme && reloaded.entries[0].profile == acme)
        #expect(DayTemplate(name: "t", entries: reloaded.entries).entries(on: day)[0].profile == acme)
    }

    /// A package counts its client's billable time from its start day; a money one at its hourly rate; days off come
    /// out of the hours bank, one daily target each.
    @Test func objectiveProgress() {
        let acme = UUID(), globex = UUID()
        let entries = [Entry(activity: .work, start: at(9), end: at(12), profile: acme),
                       Entry(activity: .break, start: at(12), end: at(12, 30)),
                       Entry(activity: .extra, start: at(13), end: at(14), profile: acme),
                       Entry(activity: .work, start: at(14), end: at(16), profile: globex),
                       Entry(activity: .work, start: cal.date(byAdding: .day, value: -1, to: at(9))!, end: cal.date(byAdding: .day, value: -1, to: at(17))!, profile: acme)]
        let hours = Objective(kind: .hours, amount: 80, profile: acme, since: at(10))
        let p = hours.progress(entries, bank: 0, dayTarget: 8 * 3600)
        #expect(p.done == 4 * 3600 && p.goal == 80 * 3600 && p.left == 76 * 3600 && !p.isDone)

        let money = Objective(kind: .money, amount: 400, rate: 100, profile: acme, since: day)
        #expect(money.progress(entries, bank: 0, dayTarget: 0).isDone)
        #expect(Objective(kind: .money, amount: 400, profile: acme, since: day).progress(entries, bank: 0, dayTarget: 0).goal == 0)

        let vacation = Objective(kind: .daysOff, amount: 5)
        let v = vacation.progress([], bank: 12 * 3600, dayTarget: 8 * 3600)
        #expect(v.goal == 40 * 3600 && v.left == 28 * 3600 && abs(v.fraction - 0.3) < 1e-9)
        #expect(vacation.progress([], bank: -3600, dayTarget: 8 * 3600).done == 0)

        #expect((42.2 * 3600).short == "43h" && (6 * 3600 + 720.0).short == "6h 12m" && 2050.0.short == "35m")
    }

    /// 3h of Acme's Work on Thu 3 Sep against a 2h package.
    @Test @MainActor func objectiveCongratulatesOnceAndRenews() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url), acme = UUID()
        store.entries = [Entry(activity: .work, start: at(9), end: at(12), profile: acme)]
        store.objectives = [Objective(kind: .hours, amount: 2, profile: acme, since: day)]
        let target = store.target(hours: 8, excluded: "")
        let id = store.objectives[0].id
        #expect(store.objectivesJustMet(target: target, bankSince: 0).map(\.id) == [id])
        #expect(store.objectivesJustMet(target: target, bankSince: 0).isEmpty)  // once
        #expect(Store(url: url).objectives[0].celebrated == true)  // a restart doesn't congratulate again

        // The extra hour carries into the new round, which isn't met yet.
        store.renewObjective(id)
        let renewed = store.progress(store.objectives[0], target: target, bankSince: 0)
        #expect(renewed.done == 3600 && renewed.goal == 2 * 3600 && !renewed.isDone)
        #expect(store.objectivesJustMet(target: target, bankSince: 0).isEmpty)
        #expect(Store(url: url).objectives[0].used == TimeInterval(2 * 3600))

        // Another hour meets it again.
        store.entries.append(Entry(activity: .work, start: at(13), end: at(14), profile: acme))
        #expect(store.objectivesJustMet(target: target, bankSince: 0).map(\.id) == [id])

        // Counting from another day starts over.
        store.objectives[0].since = at(0)
        #expect(store.objectives[0].used == nil)

        // Days off don't renew; spending them reopens the objective.
        var vacation = Objective(kind: .daysOff, amount: 1)
        vacation.renew()
        #expect(vacation.used == nil && !vacation.renews)
    }

    /// As the Objectives sheet's Delete button does it, through the section's binding.
    @Test @MainActor func deletingAnObjectiveThroughItsBinding() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        store.objectives = [Objective(kind: .hours, amount: 80), Objective(kind: .daysOff, amount: 5)]
        let keep = store.objectives[1].id
        let o = store.binding(for: store.objectives[0])
        store.deleteObjective(o.wrappedValue.id)
        #expect(store.objectives.map(\.id) == [keep])
        #expect(Store(url: url).objectives.map(\.id) == [keep])
    }

    @Test @MainActor func objectivesRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = Store(url: url)
        #expect(store.objectives.isEmpty)
        let acme = try #require(store.addProfile("Acme"))
        store.objectives.append(Objective(kind: .money, amount: 8000, rate: 100, currency: "BRL", profile: acme, since: day))
        store.binding(for: store.objectives[0]).wrappedValue.name = "Retainer"
        let reloaded = Store(url: url)
        #expect(reloaded.objectives == store.objectives && reloaded.objectives[0].name == "Retainer")
    }


    @Test @MainActor func switchingClientSplitsRunningBlock() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme")), globex = try #require(store.addProfile("Globex"))
        store.select(acme)
        store.start(.break)
        #expect(store.running?.profile == nil)  // breaks are never billed
        store.entries = [Entry(activity: .work, start: at(9), notes: ["x"], profile: acme)]
        store.select(globex, now: at(9, 0, 40))  // a quick correction relabels
        #expect(store.entries.count == 1 && store.running?.profile == globex)
        store.select(acme, now: at(10))
        #expect(store.entries.count == 2 && store.entries[0].end == at(10) && store.entries[0].profile == globex)
        #expect(store.running?.start == at(10) && store.running?.profile == acme && store.running?.notes == [])
        store.select(acme, now: at(11))
        #expect(store.entries.count == 2)
    }

    @Test @MainActor func clientCarriesOverMidnightAndIntoExtra() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme")), globex = try #require(store.addProfile("Globex"))
        store.entries = [Entry(activity: .work, start: at(17), profile: acme)]
        store.rollOver(now: cal.date(byAdding: .hour, value: 16, to: at(17))!)
        #expect(store.running?.profile == acme && store.runningSince == at(17))
        store.entries = [Entry(activity: .work, start: at(9), end: at(10), profile: globex), Entry(activity: .work, start: at(10), profile: acme)]
        #expect(store.runningSince == at(10))  // another client's block isn't the same stretch
        store.shiftToExtra(Target(seconds: 8 * 3600, since: at(0)), now: at(17, 30))
        #expect(store.running?.activity == .extra && store.running?.profile == acme)
        store.entries[store.entries.count - 1].end = at(17, 45)
        store.currentProfile = globex
        store.insert(.travel, at: at(18), length: 600)
        #expect(store.entries.last?.profile == globex)
        store.insert(.break, at: at(18, 30), length: 600)
        #expect(store.entries.last?.profile == nil)
    }

    /// A removed client leaves the picker but keeps its blocks and its name.
    @Test @MainActor func removingClientArchives() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme"))
        store.select(acme)
        store.entries = [Entry(activity: .work, start: at(9), profile: acme)]
        store.removeProfile(acme)
        #expect(store.activeProfiles.isEmpty && store.profileNames[acme] == "Acme")
        #expect(store.currentProfile == nil && store.running?.profile == acme && store.entries.count == 1)
    }

    /// Client column in the entries, a Clients sheet in the month report, and a client's own month for invoicing.
    @Test func clientExports() {
        let acme = UUID(), names = [acme: "Acme"]
        let entries = [Entry(activity: .work, start: at(9), end: at(12), notes: ["api"], profile: acme),
                       Entry(activity: .break, start: at(12), end: at(12, 15)),
                       Entry(activity: .work, start: at(12, 15), end: at(13, 15)),
                       Entry(activity: .travel, start: at(14), end: at(14, 30), profile: acme)]
        let csv = CSV.entries(entries, names: names).split(separator: "\n")
        #expect(csv[0].hasSuffix(",Hours,Client") && csv[1].hasSuffix(",3.00,Acme") && csv[2].hasSuffix(",0.25,"))

        let target = Target(seconds: 8 * 3600, since: day)
        let month = String(decoding: Report.month(entries, month: day, target: target, names: names, now: at(22)), as: UTF8.self)
        #expect(month.contains(#"<sheet name="Clients""#))
        #expect(month.contains(#"name="tblClients" displayName="tblClients" ref="A1:E4" totalsRowCount="1""#))  // Acme, No client, total
        #expect(month.contains("<f>SUBTOTAL(109,tblClients[Total])</f><v>4.5</v>"))
        #expect(month.contains(">No client<"))
        let plain = String(decoding: Report.month([entries[1]], month: day, target: target, now: at(22)), as: UTF8.self)
        #expect(!plain.contains("Clients"))  // not using clients: no sheet

        let report = String(decoding: Report.client(entries.filter { $0.profile == acme }, name: "Acme", month: day), as: UTF8.self)
        #expect(report.contains(#"<sheet name="Days""#))
        #expect(report.contains("<f>SUBTOTAL(109,tblClientDays[Total])</f><v>3.5</v>"))
        #expect(!report.contains("Balance"))
    }

    /// Both Export menus build from the store, so client names can't be left out; removed clients can still be billed.
    @Test @MainActor func storeExportsCarryClientNames() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme")), globex = try #require(store.addProfile("Globex"))
        _ = try #require(store.addProfile("Idle"))
        store.entries = [Entry(activity: .work, start: at(9), end: at(12), profile: acme),
                         Entry(activity: .travel, start: at(13), end: at(14), profile: globex)]
        store.removeProfile(globex)
        #expect(store.billedClients(inMonth: day).map(\.name) == ["Acme", "Globex"])
        let target = Target(seconds: 8 * 3600, since: day)
        let month = String(decoding: store.monthReport(day, target: target, now: at(22)), as: UTF8.self)
        #expect(month.contains(">Acme<") && month.contains(">Globex<") && !month.contains(">No client<"))
        #expect(String(decoding: store.masterWorkbook(target: target, now: at(22)), as: UTF8.self).contains(">Acme<"))
        #expect(store.entriesCSV(day).contains(",3.00,Acme"))
        let report = String(decoding: store.clientReport(store.profiles[0], month: day), as: UTF8.self)
        #expect(report.contains(">Acme<") && !report.contains(">Globex<"))
    }

    /// Switching clients restarts the client's timer but not the stretch reminder.
    @Test @MainActor func stretchCountsAcrossClientSwitch() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme")), globex = try #require(store.addProfile("Globex"))
        store.entries = [Entry(activity: .break, start: at(8, 45), end: at(9)),
                         Entry(activity: .work, start: at(9), end: at(9, 30), profile: acme),
                         Entry(activity: .work, start: at(9, 30), profile: globex)]
        #expect(store.runningSince == at(9, 30))
        #expect(store.seatedSince == at(9))
    }

    @Test func clientExportNameIsFileSafe() {
        #expect(clientExportName(day, "A/B: C") == "Outatime 2026-09 A-B- C.xlsx")
    }

    /// The tests run inside the app; that copy must leave the real data file and What's New state alone.
    @Test @MainActor func testHostStaysOffRealData() {
        #expect(OutatimeApp.isTestHost)
        #expect(OutatimeApp.storeURL != Store.defaultURL)
    }

    /// Two full weeks (10h days, then 7h days) and a Saturday of Extra; "now" is Wednesday noon of the third week.
    @Test func stats() throws {
        let week1 = cal.dateInterval(of: .weekOfYear, for: cal.date(from: DateComponents(year: 2026, month: 8, day: 31))!)!.start
        func on(_ d: Int, _ from: Int, _ to: Int, _ a: Activity = .work) -> Entry {
            let date = cal.date(byAdding: .day, value: d, to: cal.date(from: DateComponents(year: 2026, month: 8, day: 31))!)!
            return Entry(activity: a, start: cal.date(bySettingHour: from, minute: 0, second: 0, of: date)!,
                         end: cal.date(bySettingHour: to, minute: 0, second: 0, of: date)!)
        }
        var entries = (0..<5).map { on($0, 9, 19) } + (7..<12).map { on($0, 9, 16) } + [on(12, 10, 11, .extra)]
        entries += [on(14, 9, 17), on(15, 9, 17), on(16, 9, 11)]
        let now = cal.date(bySettingHour: 12, minute: 0, second: 0, of: entries.last!.start)!
        let target = Target(seconds: 8 * 3600, since: week1)
        let s = Stats(entries, target: target, bankSince: week1, now: now)

        #expect(s.weekGoal == 40 * 3600 && s.weekWorked == 18 * 3600 && s.weekLeft == 22 * 3600)
        #expect(s.bank == 6 * 3600 && s.toDayOff == 2 * 3600 && s.daysOffBanked == 0)
        #expect(abs(s.averageWeek! - 43 * 3600) < 1)
        #expect(s.averageMonth == nil)  // August started mid-month, September isn't over
        #expect(abs(s.averageDay! - 104.0 / 14 * 3600) < 1)
        #expect(s.usualStart == 9 * 60 && s.usualFinish == 17 * 60)
        #expect(s.longestDay?.worked == 10 * 3600 && cal.component(.day, from: s.longestDay!.date) == 1)
        #expect(s.extraThisMonth == 3600 && s.daysWorkedThisMonth == 13)

        // A long Wednesday: 11h still to go this week, and more than a day banked.
        let rich = Stats(entries + [on(16, 12, 23)], target: target, bankSince: week1, now: cal.date(bySettingHour: 23, minute: 30, second: 0, of: now)!)
        #expect(rich.weekLeft == 11 * 3600)
        #expect(rich.daysOffBanked == 1 && rich.bank - 8 * 3600 == 3600 * 3)
    }

    /// Several blocks at once: a client only lands on billable ones, a non-billable activity drops it.
    @Test @MainActor func selectionEdits() throws {
        let store = Store(url: FileManager.default.temporaryDirectory.appending(path: "outatime-test-\(UUID().uuidString)/data.json"))
        let acme = try #require(store.addProfile("Acme"))
        let w = Entry(activity: .work, start: at(9), end: at(10)), b = Entry(activity: .break, start: at(10), end: at(10, 15))
        let x = Entry(activity: .extra, start: at(18), end: at(19))
        store.entries = [w, b, x]
        store.assign([w.id, b.id, x.id], to: acme)
        #expect(store.entries.map(\.profile) == [acme, nil, acme])
        store.setActivity([w.id, b.id], .lunch)
        #expect(store.entries.map(\.activity) == [.lunch, .lunch, .extra] && store.entries[0].profile == nil)
        store.delete([b.id, x.id])
        #expect(store.entries.map(\.id) == [w.id])
    }

    @Test func totals() {
        #expect(1.5 * 3600 == TimeInterval(5400))
        #expect(TimeInterval(5400).hm == "1h 30m")
        #expect(Store.totals([Entry(activity: .work, start: at(9), end: at(10)),
                              Entry(activity: .work, start: at(11), end: at(11, 5))])[.work] == 3900)
    }
}

@MainActor struct WhatsNewTests {
    let releases = ["1.0.15", "1.0.14", "1.0.13"].map { WhatsNew.Release(version: $0) }

    func shown(lastSeen: String?, current: String, hasData: Bool = true) -> [String] {
        WhatsNew.unseen(releases, lastSeen: lastSeen, current: current, hasData: hasData).map(\.version)
    }

    @Test func showsWhatsNewerThanLastSeen() {
        #expect(shown(lastSeen: "1.0.14", current: "1.0.15") == ["1.0.15"])
        #expect(shown(lastSeen: "1.0.12", current: "1.0.15") == ["1.0.15", "1.0.14", "1.0.13"])  // skipped releases too
        #expect(shown(lastSeen: "1.0.14", current: "1.0.14").isEmpty)
        #expect(shown(lastSeen: "1.0.13", current: "1.0.14") == ["1.0.14"])  // notes for an unreleased version stay hidden
        #expect(shown(lastSeen: "1.0.9", current: "1.0.13") == ["1.0.13"])  // numeric, not alphabetical
    }

    /// A fresh install has nothing to catch up on; an update from before What's New existed has no last-seen version but has data.
    @Test func firstLaunch() {
        #expect(shown(lastSeen: nil, current: "1.0.13", hasData: false).isEmpty)
        #expect(shown(lastSeen: nil, current: "1.0.13", hasData: true) == ["1.0.13"])
    }

    /// At launch the window is opened with the version to catch up from — its content can't come from shared state,
    /// which the window reads before the launch check runs.
    @Test func launchOpensFromLastSeen() {
        let releases = [WhatsNew.Release(version: "1.1")]
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: "1.0.12", current: "1.1", hasData: true) == "1.0.12")
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: nil, current: "1.1", hasData: true) == "0")  // updated from before 1.1
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: "1.1", current: "1.1", hasData: true) == nil)
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: nil, current: "1.1", hasData: false) == nil)  // fresh install
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: "1.1.1", current: "1.1.2", hasData: true) == nil)  // no notes for 1.1.2
    }

    /// 1.1 opened the window empty, so its users get 1.1's notes again with the next release.
    @Test func catchesUpAfterEmpty11() {
        let releases = ["1.1.1", "1.1"].map { WhatsNew.Release(version: $0) }
        #expect(WhatsNew.unseen(releases, lastSeen: "1.1", current: "1.1.1", hasData: true).map(\.version) == ["1.1.1", "1.1"])
        #expect(WhatsNew.unseen(releases, lastSeen: "1.1.1", current: "1.1.1", hasData: true).isEmpty)
    }

    /// A beta opens nothing and remembers nothing, so its testers still get the notes when the release ships.
    @Test func betasLeaveWhatsNewAlone() {
        let releases = [WhatsNew.Release(version: "1.3"), WhatsNew.Release(version: "1.2")]
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: "1.2", current: "1.3-beta.1", hasData: true) == nil)
        #expect(WhatsNew.recordsLastSeen("1.3-beta.1") == false && WhatsNew.recordsLastSeen("1.3"))
        #expect(WhatsNew.catchUpFrom(releases, lastSeen: "1.2", current: "1.3", hasData: true) == "1.2")
    }

    @Test func everyReleaseHasNotes() {
        #expect(WhatsNew.releases.allSatisfy { !$0.new.isEmpty || !$0.fixed.isEmpty })
    }
}

nonisolated struct LocalizationTests {
    /// Every user-facing key must carry both translations, so a new string can't ship half-localized.
    @Test func catalogIsComplete() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../Outatime/Localizable.xcstrings")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        #expect(strings.count > 40)
        let languages = Language.allCases.map(\.rawValue).filter { $0 != "system" && $0 != "en" }
        #expect(languages.count == 7)
        for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false {
            let locs = entry["localizations"] as? [String: Any] ?? [:]
            for code in languages { #expect(locs[code] != nil, "missing \(code) translation for \(key)") }
        }
    }

    /// The manual opens in the app's language; on System, in the first preferred language it has.
    @Test func manualFollowsLanguage() {
        let base = "https://mrbarkan.github.io/Outatime/manual/"
        #expect(Language.en.manualURL().absoluteString == base)
        #expect(Language.de.manualURL().absoluteString == base + "de/")
        #expect(Language.system.manualURL(preferred: ["pt-PT", "en"]).absoluteString == base + "pt-BR/")
        #expect(Language.system.manualURL(preferred: ["zh-Hant-TW"]).absoluteString == base + "zh-Hans/")
        #expect(Language.system.manualURL(preferred: ["ko-KR", "ja-JP"]).absoluteString == base + "ja/")
        #expect(Language.system.manualURL(preferred: ["ko-KR"]).absoluteString == base)
    }
}
