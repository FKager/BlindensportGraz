import XCTest
@testable import BlindensportGraz

/// Invitations for courses and other events, not only tournaments: a
/// Langlaufkurs-Ausschreibung came out as "Blindensport-Turnier" (user
/// report 2026-12-06). Names, phones and addresses here are made up.
@MainActor
final class InvitationFieldHintsTests: XCTestCase {
    private let course = """
        AUSSCHREIBUNG
        Schilanglaufkurs für blinde/sehbehinderte Schüler und Studenten
        Zeit: 02.01. bis 06.01.2027
        Ort: Ramsau am Dachstein
        Veranstalter: Österreichischer Behindertensportverband
        Kursleitung: Max Muster und Eva Beispiel
        Quartier: Gasthof Beispiel (Fam. Muster), A-8972 Ramsau Nr. 31; Tel. 0664 0000000
        Kursbeginn: 02.01.2027 (Samstag) mittags
        Kursende: 06.01.2027 vormittags (Mittwoch)
        Meldeschluss: 31.10.2026 (begrenzte Teilnehmerzahl)
        Kursbeitrag: € 80,00 (€ 20/Tag)
        Das Tragen der "Blindenkäfer" auf der Loipe ist Pflicht!
        Meldungen an: Max Muster, Musterstraße 1/2, 8010 Graz
        Tel. 0699 0000000; E-Mail: max@example.org

        ANMELDUNG zum Langlaufkurs Ramsau 02.01. – 06.01.2027:
        Ort und Datum: Bitte diese Anmeldung mailen oder postalisch übermitteln an:
        Max Muster, Musterstr. 1/2, 8010 Graz
        Mehr Info zur Austria Ski Card unter www.example.org
        """

    private let tournament = """
        Einladung zum 10. Grazer Torballturnier
        Austragungsort: Sporthalle Beispiel, Hauptstraße 5, 8020 Graz
        Spieltage: 14. und 15. März 2027
        Schiedsrichter: werden gestellt
        Anmeldung an: Torballverein, Musterweg 1, 1010 Wien
        Nenngeld: € 50,00 pro Mannschaft
        """

    private let now = Date(timeIntervalSince1970: 1_780_000_000) // 2026-05-28

    func testACourseKeepsItsOwnTitleSportPlaceAndNotes() {
        let draft = TournamentInvitationImporter.heuristicDraft(fromText: course)
        XCTAssertEqual(draft.title, "Schilanglaufkurs für blinde/sehbehinderte Schüler und Studenten")
        XCTAssertEqual(draft.sport, "Ski")
        XCTAssertTrue(draft.sportFound)
        XCTAssertEqual(draft.location, "Ramsau am Dachstein")
        XCTAssertEqual(draft.street, "Ramsau Nr. 31")
        XCTAssertEqual(draft.zip, "8972")
        XCTAssertEqual(draft.city, "Ramsau am Dachstein")
        XCTAssertTrue(draft.notes.contains("Kursleitung: Max Muster und Eva Beispiel"), draft.notes)
        XCTAssertTrue(draft.notes.contains("Meldeschluss: 31.10.2026 (begrenzte Teilnehmerzahl)"), draft.notes)
        XCTAssertTrue(draft.notes.contains("Kursbeitrag: € 80,00 (€ 20/Tag)"), draft.notes)
        XCTAssertTrue(draft.notes.contains("Tel. 0699 0000000; E-Mail: max@example.org"), draft.notes)
        XCTAssertFalse(draft.notes.contains("Blindenkäfer"), draft.notes)
    }

    func testACourseIsALanglaufkursNotATournament() {
        let types: [(name: String, behavior: EventType.Behavior)] = [
            ("Training", .training), ("Turnier", .tournament), ("Kurs", .event), ("Langlaufkurs", .event)]
        let title = InvitationFieldHints.title(in: course)
        XCTAssertEqual(InvitationEventTypeDetector.detect(title: title, text: course, types: types),
                       .init(typeName: "Langlaufkurs", behavior: .event))
    }

    func testTheTypeNameAtTheEndOfACompoundTitleCounts() {
        XCTAssertTrue(InvitationEventTypeDetector.endsCompound("Langlaufkurs", in: "Schilanglaufkurs 2027"))
        XCTAssertFalse(InvitationEventTypeDetector.endsCompound("Kurs", in: "Diskurs"))
    }

    func testAMadeUpTitleOrSportFromTheModelIsReplaced() {
        XCTAssertEqual(InvitationFieldHints.checkedTitle("Blindensport-Turnier", text: course),
                       "Schilanglaufkurs für blinde/sehbehinderte Schüler und Studenten")
        XCTAssertEqual(InvitationFieldHints.checkedTitle("Ausschreibung Schilanglaufkurs für blinde/sehbehinderte Schüler und Studenten",
                                                         text: course),
                       "Schilanglaufkurs für blinde/sehbehinderte Schüler und Studenten")
        XCTAssertEqual(InvitationFieldHints.checkedSport("Blindensport", title: "Schilanglaufkurs", text: course), "Ski")
        XCTAssertEqual(InvitationFieldHints.checkedSport("Langlauf", title: "", text: ""), "Ski")
        XCTAssertEqual(InvitationFieldHints.checkedSport("torball", title: "", text: ""), "Torball")
    }

    func testATournamentStillReadsAsBefore() {
        let draft = TournamentInvitationImporter.heuristicDraft(fromText: tournament)
        XCTAssertEqual(draft.title, "10. Grazer Torballturnier")
        // "Schiedsrichter" is no ski word.
        XCTAssertEqual(draft.sport, "Torball")
        XCTAssertEqual(draft.street, "Hauptstraße 5")
        XCTAssertEqual(draft.zip, "8020")
        XCTAssertEqual(draft.city, "Graz")
        XCTAssertEqual(draft.location, "Sporthalle Beispiel, Hauptstraße 5, 8020 Graz")
        XCTAssertTrue(draft.notes.contains("Nenngeld: € 50,00 pro Mannschaft"), draft.notes)
    }

    func testTheRegistrationAddressIsNeverTheVenue() {
        let text = """
            Einladung zum Showdown-Turnier
            Meldungen an: Max Muster, Musterstraße 1, 1010 Wien
            """
        XCTAssertNil(InvitationFieldHints.venueAddress(in: text))
        let filtered = InvitationFieldHints.withoutRegistrationAddresses(text)
        XCTAssertFalse(filtered.contains("Musterstraße"), filtered)
    }
}
