import XCTest
import SwiftData
@testable import BlindensportGraz

/// Shared Teilnehmerliste (user request 2026-12-18): reading names, the
/// suggested event, matching with the roster and saving.
@MainActor
final class ParticipantListImportTests: XCTestCase {
    private var context: ModelContext!
    private let calendar = ActivityOverview.clubCalendar

    override func setUpWithError() throws {
        let config = ModelConfiguration(schema: AppModelSchema.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        context = ModelContext(try ModelContainer(for: AppModelSchema.schema, configurations: [config]))
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: - Reading

    func testTheSportAustriaFormIsReadFromItsNameColumnFamilyNameFirst() throws {
        let team = Team(name: "Torball 1", sport: "Torball")
        context.insert(team)
        let people = [("Anneliese", "Grünwald-Öfner"), ("Karl-Heinz", "Dörflinger"), ("Mizzi", "O'Brien-Weiß")]
        let memberships = people.map { first, last -> TeamMembership in
            let member = Member(firstName: first, lastName: last, city: "Graz")
            context.insert(member)
            let membership = TeamMembership(member: member, team: team)
            context.insert(membership)
            return membership
        }
        let url = try TeilnehmerlisteExporter.export(context: TeilnehmerlisteContext(
            betrifft: "Torball-Cup Wien", ort: "Wien", startDate: day(2026, 3, 7), endDate: day(2026, 3, 8),
            attendedMemberships: memberships))

        let text = try XLSXTextExtractor.text(fromFileAt: url, maxBytes: 20 * 1024 * 1024)
        XCTAssertTrue(ParticipantListImporter.looksLikeList(text: text, fileName: "Liste.xlsx"),
                      "the form's heading says Teilnehmerinnenliste")
        let read = ParticipantListImporter.heuristicNames(in: text)
        XCTAssertTrue(read.fromNameColumn)
        XCTAssertEqual(Set(read.names.map(\.fullName)), ["Anneliese Grünwald-Öfner", "Karl-Heinz Dörflinger", "Mizzi O'Brien-Weiß"])
        XCTAssertEqual(ParticipantListImporter.title(in: text), "Torball-Cup Wien")
        XCTAssertTrue(ParticipantListImporter.dates(in: text).contains(calendar.startOfDay(for: day(2026, 3, 7))),
                      "the form's date cells (Excel day numbers) are read as dates")
    }

    func testFirstAndLastNameColumnsAndCapitals() {
        let text = "Teilnehmerliste\nNr.\tVorname\tNachname\tVerein\n1\tAnna\tAuer\tGVSC\n2\tMAX\tBERGER\tGVSC\n3\t\t\t\n"
        let read = ParticipantListImporter.heuristicNames(in: text)
        XCTAssertTrue(read.fromNameColumn)
        XCTAssertEqual(read.names.map(\.fullName), ["Anna Auer", "Max Berger"])
    }

    func testAPlainListSkipsHeadingsNumbersAndAddresses() {
        let text = """
        TEILNEHMERLISTE
        Langlaufkurs Ramsau 2026
        1. Anna Auer
        2) Berger, Max
        3 Ida Maria Cerny
        Grazer Straße 5, 8010 Graz
        Unterschrift
        Anna Auer
        """
        let read = ParticipantListImporter.heuristicNames(in: text)
        XCTAssertFalse(read.fromNameColumn)
        XCTAssertEqual(read.names.map(\.fullName), ["Anna Auer", "Max Berger", "Ida Maria Cerny"],
                       "each person once; 'Berger, Max' has the family name first")
    }

    func testListsAreToldFromInvitations() {
        XCTAssertTrue(ParticipantListImporter.looksLikeList(text: "Hallo", fileName: "TN-Sportler-1.xlsx"))
        XCTAssertTrue(ParticipantListImporter.looksLikeList(text: "Anwesenheitsliste\nAnna Auer", fileName: "a.pdf"))
        XCTAssertFalse(ParticipantListImporter.looksLikeList(
            text: "Einladung zum Torball-Cup\nDie Teilnehmer werden gebeten, pünktlich zu sein.", fileName: "Einladung.pdf"))
    }

    func testNameKeyIgnoresOrderCaseAndAccents() {
        XCTAssertEqual(ParticipantListImporter.key("Zoë Müller"), ParticipantListImporter.key("MULLER zoe"))
    }

    func testExcelDayNumbersBecomeDatesOtherNumbersStay() {
        XCTAssertEqual(XLSXTextExtractor.number("46088"), "07.03.2026")
        XCTAssertEqual(XLSXTextExtractor.number("12"), "12")
        XCTAssertEqual(XLSXTextExtractor.number("46088.5"), "46088.5")
        XCTAssertEqual(XLSXTextExtractor.columnIndex("AB12"), 27)
    }

    // MARK: - Event and roster

    func testTheEventIsSuggestedByDayThenTitle() throws {
        let cup = Tournament(title: "Torball-Cup Wien", sport: "Torball", location: "Wien",
                             startDate: day(2026, 3, 7), endDate: day(2026, 3, 8))
        let course = SportEvent(title: "Langlaufkurs Ramsau", sport: "", location: "Ramsau",
                                startDate: day(2026, 1, 10), endDate: day(2026, 1, 12))
        context.insert(cup)
        context.insert(course)
        let events = [cup, course] as [SportEvent]

        XCTAssertEqual(ParticipantListImport.suggestedEvent(
            for: ParticipantList(dates: [day(2026, 3, 8)]), in: events)?.id, cup.id)
        XCTAssertEqual(ParticipantListImport.suggestedEvent(
            for: ParticipantList(title: "Langlaufkurs in der Ramsau"), in: events)?.id, course.id)
        XCTAssertNil(ParticipantListImport.suggestedEvent(for: ParticipantList(title: "Sommerfest"), in: events))
    }

    func testRowsMatchTheRosterAndTurnNewNamesLikeTheMatchedOnes() throws {
        let event = SportEvent(title: "Feier", sport: "", location: "Graz", startDate: day(2026, 6, 1), endDate: day(2026, 6, 1))
        let anna = Member(firstName: "Anna", lastName: "Auer")
        let max = User(email: "m@example.org", firstName: "Max", lastName: "Berger")
        context.insert(event)
        context.insert(anna)
        context.insert(max)
        context.insert(EventMembership(member: anna, event: event))
        // The list has the family name first, read as "first last".
        let names = [ParticipantName(firstName: "Auer", lastName: "Anna"),
                     ParticipantName(firstName: "Berger", lastName: "Max"),
                     ParticipantName(firstName: "Cerny", lastName: "Ida")]

        let rows = ParticipantListImport.rows(for: names, event: event, users: [max], members: [anna])

        XCTAssertTrue(rows[0].alreadyThere)
        guard case .user(let user) = rows[1].person else { return XCTFail("Max is a registered user") }
        XCTAssertEqual(user.id, max.id)
        XCTAssertTrue(rows[2].isNew)
        XCTAssertEqual(rows[2].name, ParticipantName(firstName: "Ida", lastName: "Cerny"),
                       "the new name is turned round like the matched ones")
    }

    // MARK: - Saving

    func testAnEventGetsEveryoneAsMembersNewOnesCreatedAndTheFileKept() throws {
        let admin = User(email: "a@example.org", firstName: "Ada", lastName: "Admin", role: .admin)
        let event = SportEvent(title: "Feier", sport: "", location: "Graz", startDate: day(2026, 6, 1), endDate: day(2026, 6, 1))
        let anna = Member(firstName: "Anna", lastName: "Auer")
        context.insert(admin)
        context.insert(event)
        context.insert(anna)
        let list = ParticipantList(names: [ParticipantName(firstName: "Anna", lastName: "Auer"),
                                           ParticipantName(firstName: "Ida", lastName: "Cerny")],
                                   fileName: "Teilnehmerliste.pdf", fileData: Data("%PDF-1.4".utf8))
        let rows = ParticipantListImport.rows(for: list.names, event: event, users: [], members: [anna])

        let result = ParticipantListImport.apply(rows, to: event, list: list, currentUser: admin, teams: [],
                                                 modelContext: context)

        XCTAssertEqual(result, ParticipantListResult(added: 2, created: 1, skippedNew: 0, documentSaved: true))
        XCTAssertEqual(Set(event.directMembers.map(\.displayName)), ["Anna Auer", "Ida Cerny"])
        let ida = try XCTUnwrap(try context.fetch(FetchDescriptor<Member>()).first { $0.lastName == "Cerny" })
        XCTAssertFalse(ida.memberOfGVSC, "created like 'Neues Mitglied': not a GVSC member")
        let documents = try context.fetch(FetchDescriptor<TournamentInvitation>())
        XCTAssertEqual(documents.map(\.fileName), ["Teilnehmerliste.pdf"])
        XCTAssertEqual(documents.first?.owner?.id, event.id, "an event keeps documents too")
    }

    func testATournamentMarksEveryonePresentViaItsTeamsOrTheCatchAllTeam() throws {
        let admin = User(email: "a@example.org", firstName: "Ada", lastName: "Admin", role: .admin)
        let team = Team(name: "Torball 1", sport: "Torball")
        let anna = Member(firstName: "Anna", lastName: "Auer")
        let max = Member(firstName: "Max", lastName: "Berger")
        context.insert(admin)
        context.insert(team)
        context.insert(anna)
        context.insert(max)
        let inTeam = TeamMembership(member: anna, team: team)
        context.insert(inTeam)
        let cup = Tournament(title: "Cup", sport: "Torball", location: "Wien", startDate: day(2026, 3, 7),
                             endDate: day(2026, 3, 8), teams: [team])
        context.insert(cup)
        try context.save()
        let list = ParticipantList(names: [ParticipantName(firstName: "Anna", lastName: "Auer"),
                                           ParticipantName(firstName: "Max", lastName: "Berger")],
                                   fileName: "TN.xlsx", fileData: nil)
        let rows = ParticipantListImport.rows(for: list.names, event: cup, users: [], members: [anna, max])

        let result = ParticipantListImport.apply(rows, to: cup, list: list, currentUser: admin, teams: [team],
                                                 modelContext: context)

        XCTAssertEqual(result.added, 2)
        let present = cup.attendances.filter(\.attended).map(\.membership.displayName)
        XCTAssertEqual(Set(present), ["Anna Auer", "Max Berger"])
        XCTAssertTrue(cup.teams.contains { $0.name == TeamService.catchAllTeamName },
                      "Max, in none of the tournament's teams, joined the catch-all team")
        XCTAssertEqual(cup.attendances.first { $0.membership.member?.id == anna.id }?.membership.id, inTeam.id,
                       "Anna is marked present through her own team")
    }

    func testACoachCannotCreateMembersSoNewPeopleAreSkipped() throws {
        let coach = User(email: "c@example.org", firstName: "Cora", lastName: "Coach", role: .coach)
        let event = SportEvent(title: "Feier", sport: "", location: "Graz", startDate: day(2026, 6, 1), endDate: day(2026, 6, 1))
        context.insert(coach)
        context.insert(event)
        let list = ParticipantList(names: [ParticipantName(firstName: "Ida", lastName: "Cerny")], fileName: "TN.txt")
        let rows = ParticipantListImport.rows(for: list.names, event: event, users: [], members: [])

        let result = ParticipantListImport.apply(rows, to: event, list: list, currentUser: coach, teams: [],
                                                 modelContext: context)

        XCTAssertEqual(result, ParticipantListResult(added: 0, created: 0, skippedNew: 1, documentSaved: false))
        XCTAssertTrue(try context.fetch(FetchDescriptor<Member>()).isEmpty)
    }
}
