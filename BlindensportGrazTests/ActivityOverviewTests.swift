import XCTest
import SwiftData
import ZIPFoundation
@testable import BlindensportGraz

/// Verein › "Aktivitäten": which events are listed, who counts as attendee,
/// and the Excel file.
@MainActor
final class ActivityOverviewTests: XCTestCase {
    private var context: ModelContext!
    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Vienna")!
        return cal
    }()

    override func setUpWithError() throws {
        let config = ModelConfiguration(schema: AppModelSchema.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        context = ModelContext(try ModelContainer(for: AppModelSchema.schema, configurations: [config]))
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 18) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testListsEventsAndTournamentsOfTheYearByDateButNoTrainings() throws {
        let team = Team(name: "A", sport: "Torball")
        context.insert(team)
        let party = SportEvent(title: "Weihnachtsfeier", sport: "", location: "Graz",
                               startDate: date(2026, 12, 12), endDate: date(2026, 12, 12, hour: 22), notes: "  Mit Buffet \n")
        party.kind = "event"
        let cup = Tournament(title: "Torball-Cup", sport: "Torball", location: "Wien",
                             startDate: date(2026, 3, 7), endDate: date(2026, 3, 8))
        let training = Training(title: "Torballtraining", sport: "Torball", location: "Graz",
                                startDate: date(2026, 2, 1), teams: [team])
        let lastYear = Tournament(title: "Alt", sport: "Torball", location: "Graz",
                                  startDate: date(2025, 12, 31), endDate: date(2025, 12, 31))
        context.insert(party)
        context.insert(cup)
        context.insert(training)
        context.insert(lastYear)
        try context.save()

        let rows = ActivityOverview.rows(year: 2026, events: try context.fetch(FetchDescriptor<SportEvent>()), calendar: calendar)

        XCTAssertEqual(rows.map(\.title), ["Torball-Cup", "Weihnachtsfeier"])
        XCTAssertEqual(rows.last?.notes, "Mit Buffet", "note trimmed")
        XCTAssertEqual(rows.first?.typeName, cup.typeName)
        XCTAssertEqual(rows.last?.typeName, party.typeName.isEmpty ? "Veranstaltung" : party.typeName,
                       "an event without a type still names one")
        XCTAssertFalse(rows.contains { $0.typeName.isEmpty })
    }

    func testTournamentAttendeesAreThosePresentEventAttendeesThosePicked() throws {
        let team = Team(name: "A", sport: "Torball")
        let zoe = Member(firstName: "Zoe", lastName: "Zach")
        let max = Member(firstName: "Max", lastName: "Berger")
        let absent = Member(firstName: "Ida", lastName: "Cerny")
        context.insert(team)
        [zoe, max, absent].forEach { context.insert($0) }
        let zoeIn = TeamMembership(member: zoe, team: team)
        let maxIn = TeamMembership(member: max, team: team, role: .coach)
        let absentIn = TeamMembership(member: absent, team: team)
        [zoeIn, maxIn, absentIn].forEach { context.insert($0) }

        let cup = Tournament(title: "Cup", sport: "Torball", location: "Wien",
                             startDate: date(2026, 3, 7), endDate: date(2026, 3, 7), teams: [team])
        context.insert(cup)
        context.insert(Attendance(event: cup, membership: maxIn, attended: true))
        context.insert(Attendance(event: cup, membership: zoeIn, attended: true))
        context.insert(Attendance(event: cup, membership: absentIn, attended: false))

        let party = SportEvent(title: "Feier", sport: "", location: "Graz",
                               startDate: date(2026, 6, 1), endDate: date(2026, 6, 1))
        party.kind = "event"
        context.insert(party)
        context.insert(EventMembership(member: max, event: party))
        context.insert(EventMembership(member: absent, event: party))
        context.insert(Attendance(event: party, membership: maxIn, attended: true)) // same person once
        try context.save()

        let cupPeople = ActivityOverview.attendees(of: cup)
        XCTAssertEqual(cupPeople.athletes, [zoeIn.displayName], "Sportler:innen first, though Zach sorts after Berger")
        XCTAssertEqual(cupPeople.staff, [maxIn.displayName])
        let partyPeople = ActivityOverview.attendees(of: party)
        XCTAssertEqual(partyPeople.athletes, [absentIn.displayName], "picked directly, no team role: Sportler:in")
        XCTAssertEqual(partyPeople.staff, [maxIn.displayName], "present as coach: the role decides")
    }

    func testAttendeesTextPutsTheRestAfterASeparator() {
        XCTAssertEqual(ActivityOverview.attendeesText(athletes: ["Zoe Zach", "Ida Cerny"], staff: ["Max Berger"]),
                       "Zoe Zach, Ida Cerny – Betreuer:innen: Max Berger")
        XCTAssertEqual(ActivityOverview.attendeesText(athletes: ["Zoe Zach"], staff: []), "Zoe Zach")
        XCTAssertEqual(ActivityOverview.attendeesText(athletes: [], staff: ["Max Berger"]), "Betreuer:innen: Max Berger")
        XCTAssertEqual(ActivityOverview.attendeesLines(athletes: ["Zoe Zach", "Ida Cerny"], staff: ["Max Berger"]),
                       "Zoe Zach\nIda Cerny\nBetreuer:innen:\nMax Berger")
        XCTAssertEqual(ActivityOverview.attendeesLines(athletes: ["Zoe Zach"], staff: []), "Zoe Zach")
        XCTAssertEqual(ActivityOverview.attendeesLines(athletes: [], staff: ["Max Berger"]), "Betreuer:innen:\nMax Berger")
    }

    func testYearsOfferEveryYearWithAnEventOrTournamentAndTheCurrentOne() throws {
        let team = Team(name: "A", sport: "Torball")
        context.insert(team)
        let old = Tournament(title: "Alt", sport: "Torball", location: "Graz",
                             startDate: date(2018, 5, 1), endDate: date(2018, 5, 1))
        let training = Training(title: "T", sport: "Torball", location: "Graz", startDate: date(2015, 2, 1), teams: [team])
        context.insert(old)
        context.insert(training)
        try context.save()

        let years = ActivityOverview.years(events: try context.fetch(FetchDescriptor<SportEvent>()),
                                           now: date(2026, 12, 1), calendar: calendar)

        XCTAssertEqual(years, [2026, 2018], "trainings don't add a year")
    }

    func testCostIsPraePlusLoggedEventCostsOfTheEvent() throws {
        let team = Team(name: "A", sport: "Torball")
        let max = Member(firstName: "Max", lastName: "Berger")
        context.insert(team)
        context.insert(max)
        let maxIn = TeamMembership(member: max, team: team)
        context.insert(maxIn)
        let cup = Tournament(title: "Cup", sport: "Torball", location: "Wien",
                             startDate: date(2026, 3, 7), endDate: date(2026, 3, 7), teams: [team])
        let party = SportEvent(title: "Feier", sport: "", location: "Graz",
                               startDate: date(2026, 6, 1), endDate: date(2026, 6, 1))
        party.kind = "event"
        context.insert(cup)
        context.insert(party)
        let attendance = Attendance(event: cup, membership: maxIn, attended: true)
        attendance.praeAmount = 40
        context.insert(attendance)
        let hall = BudgetEntry(category: .eventCost, amount: 60.5, event: cup)
        let other = BudgetEntry(category: .otherExpense, amount: 99, event: cup)
        let donation = BudgetEntry(category: .donation, amount: 500, event: party)
        [hall, other, donation].forEach { context.insert($0) }
        try context.save()

        let rows = ActivityOverview.rows(year: 2026, events: try context.fetch(FetchDescriptor<SportEvent>()),
                                         budgetEntries: [hall, other, donation], calendar: calendar)

        XCTAssertEqual(rows.first { $0.title == "Cup" }?.cost, 100.5, "PRAE + Veranstaltungskosten, not other expenses")
        XCTAssertNil(rows.first { $0.title == "Feier" }?.cost, "income is no cost")
    }

    func testThePlaceIsTheCityWithAForeignCountryElseTheVenue() {
        let start = date(2026, 3, 7)
        XCTAssertEqual(ActivityOverview.place(of: SportEvent(title: "A", sport: "", location: "Graz",
                                                             startDate: start, endDate: start)), "Graz")
        XCTAssertEqual(ActivityOverview.place(of: SportEvent(title: "B", sport: "", location: "Halle", city: "Prag",
                                                             country: "Tschechien", startDate: start, endDate: start)),
                       "Prag, Tschechien")
        XCTAssertEqual(ActivityOverview.place(of: SportEvent(title: "C", sport: "", location: "Halle", city: "Linz",
                                                             country: "Österreich", startDate: start, endDate: start)),
                       "Linz")
    }

    func testTheClubCalendarIsVienna() {
        XCTAssertEqual(ActivityOverview.clubCalendar.timeZone.identifier, "Europe/Vienna")
    }

    func testExcelSerialIsTheLocalCalendarDay() {
        XCTAssertEqual(ActivityOverviewExporter.excelSerial(date(2026, 1, 1, hour: 0), calendar: calendar), 46023)
        XCTAssertEqual(ActivityOverviewExporter.excelSerial(date(2026, 1, 8, hour: 23), calendar: calendar), 46030)
    }

    func testExportWritesAWorkbookWithHeaderAndEscapedRows() throws {
        let rows = [
            ActivityOverview.Row(id: UUID(), startDate: date(2026, 3, 7), endDate: date(2026, 3, 8),
                                 title: "Cup <A&B>", typeName: "Turnier", athletes: ["Zoe Auer", "Ida Cerny"], staff: ["Max Berger"], notes: "",
                                 cost: 123.456, place: "Prag, Tschechien"),
            ActivityOverview.Row(id: UUID(), startDate: date(2026, 6, 1), endDate: date(2026, 6, 1, hour: 22),
                                 title: "Feier", typeName: "Vereinsveranstaltung", athletes: [], staff: [], notes: "Mit Buffet", cost: nil),
        ]

        let url = try ActivityOverviewExporter.export(year: 2026, rows: rows, calendar: calendar)
        XCTAssertEqual(url.lastPathComponent, "Vereinsaktivitäten 2026.xlsx")
        let otherURL = try ActivityOverviewExporter.export(year: 2024, rows: rows, calendar: calendar)
        var otherData = Data()
        let otherArchive = try Archive(url: otherURL, accessMode: .read)
        _ = try otherArchive.extract(try XCTUnwrap(otherArchive["xl/worksheets/sheet1.xml"])) { otherData.append($0) }
        let otherSheet = String(decoding: otherData, as: UTF8.self)
        XCTAssertTrue(otherSheet.contains(">Aktivitäten 2024</t>"), "title shows the chosen year")
        XCTAssertFalse(otherSheet.contains("2026</t>"), "no other year in the title")

        let archive = try Archive(url: url, accessMode: .read)
        XCTAssertEqual(Set(archive.map(\.path)), ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml",
                                                  "xl/_rels/workbook.xml.rels", "xl/styles.xml", "xl/worksheets/sheet1.xml"])
        var data = Data()
        _ = try archive.extract(try XCTUnwrap(archive["xl/worksheets/sheet1.xml"])) { data.append($0) }
        let sheet = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(sheet.contains("<row r=\"1\"><c r=\"A1\" s=\"5\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Aktivitäten 2026</t>"),
                      "title row")
        XCTAssertTrue(sheet.contains("<c r=\"A2\" s=\"1\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Datum</t>"), "header in row 2")
        for header in ActivityOverviewExporter.headers { XCTAssertTrue(sheet.contains(">\(header)</t>"), header) }
        XCTAssertTrue(sheet.contains("Cup &lt;A&amp;B&gt;"))
        XCTAssertTrue(sheet.contains("<c r=\"E3\" s=\"3\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Prag, Tschechien</t>"),
                      "Ort in its own column")
        XCTAssertFalse(sheet.contains("r=\"E4\""), "no place: empty cell")
        XCTAssertTrue(sheet.contains(">Zoe Auer\nIda Cerny\nBetreuer:innen:\nMax Berger</t>"), "one member per line")
        XCTAssertTrue(sheet.contains("<c r=\"A3\" s=\"2\"><v>46088</v></c><c r=\"B3\" s=\"2\"><v>46089</v></c>"),
                      "multi-day tournament gets an end date")
        XCTAssertFalse(sheet.contains("r=\"B4\""), "one-day event: no end date")
        XCTAssertTrue(sheet.contains("Mit Buffet"))
        XCTAssertTrue(sheet.contains("<c r=\"G3\" s=\"4\"><v>123.46</v></c>"), "cost as a euro number")
        XCTAssertFalse(sheet.contains("r=\"G4\""), "no cost entered: empty cell")
        XCTAssertTrue(sheet.contains("<autoFilter ref=\"A2:H4\"/>"))
        var workbook = Data()
        _ = try archive.extract(try XCTUnwrap(archive["xl/workbook.xml"])) { workbook.append($0) }
        XCTAssertTrue(String(decoding: workbook, as: UTF8.self).contains("'Aktivitäten 2026'!$A$2:$H$4</definedName>"),
                      "hidden filter range matches the autoFilter")
        for part in archive where part.path.hasSuffix(".xml") || part.path.hasSuffix(".rels") {
            var xml = Data()
            _ = try archive.extract(part) { xml.append($0) }
            XCTAssertTrue(XMLParser(data: xml).parse(), "\(part.path) is well-formed XML")
        }
    }
}
