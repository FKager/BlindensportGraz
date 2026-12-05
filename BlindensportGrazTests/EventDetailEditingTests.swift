import XCTest
import SwiftData
@testable import BlindensportGraz

/// Editing a plain event in EventDetailView: every field is editable, the
/// title stays required, old events keep their type, duplicates are found.
@MainActor
final class EventDetailEditingTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppModelSchema.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: AppModelSchema.schema, configurations: [config]))
    }

    private let start = Date(timeIntervalSince1970: 1_760_000_000)

    func testTitleIsRequired() {
        XCTAssertEqual(EventDetailView.missingInput(title: ""), "Bitte gib einen Titel ein.")
        XCTAssertEqual(EventDetailView.missingInput(title: "  \n"), "Bitte gib einen Titel ein.")
        XCTAssertNil(EventDetailView.missingInput(title: "Ausflug"))
    }

    func testLegacyTypeMovesOutOfSport() {
        let event = SportEvent(title: "Kursabend", sport: "Kurs", location: "Graz", startDate: start, endDate: start)
        XCTAssertEqual(event.typeName, "Kurs")
        event.moveLegacyTypeOutOfSport()
        XCTAssertEqual(event.eventType, "Kurs")
        XCTAssertEqual(event.sport, "")
        XCTAssertEqual(event.typeName, "Kurs")
    }

    func testTypedEventsAndOtherKindsKeepTheirSport() {
        let typed = SportEvent(title: "Turnier-Besuch", sport: "Torball", location: "Graz", startDate: start, endDate: start)
        typed.eventType = "Ausflug"
        typed.moveLegacyTypeOutOfSport()
        XCTAssertEqual(typed.eventType, "Ausflug")
        XCTAssertEqual(typed.sport, "Torball")

        let training = Training(title: "Abend", sport: "Torball", location: "Graz", startDate: start)
        training.moveLegacyTypeOutOfSport()
        XCTAssertEqual(training.eventType, "")
        XCTAssertEqual(training.sport, "Torball")
    }

    func testEditedFieldsPersist() throws {
        let context = try makeContext()
        let event = SportEvent(title: "Alt", sport: "", location: "Graz", startDate: start, endDate: start)
        context.insert(event)
        try context.save()

        event.title = "Neu"
        event.eventType = "Ausflug"
        event.sport = "Goalball"
        event.location = "Halle"
        event.street = "Hauptplatz 1"
        event.zip = "8010"
        event.city = "Graz"
        event.country = "Österreich"
        event.notes = "Mitbringen: Trinkflasche"
        try context.save()

        let id = event.id
        let fetched = try XCTUnwrap(context.fetch(FetchDescriptor<SportEvent>(predicate: #Predicate { $0.id == id })).first)
        XCTAssertEqual(fetched.title, "Neu")
        XCTAssertEqual(fetched.eventType, "Ausflug")
        XCTAssertEqual(fetched.sport, "Goalball")
        XCTAssertEqual(fetched.location, "Halle")
        XCTAssertEqual(fetched.fullAddress.isEmpty, false)
        XCTAssertEqual(fetched.notes, "Mitbringen: Trinkflasche")
    }

    func testEditingIntoAnotherEventIsADuplicateButNotItself() throws {
        let context = try makeContext()
        let a = SportEvent(title: "Ausflug", sport: "", location: "Graz", startDate: start, endDate: start)
        let b = SportEvent(title: "Treffen", sport: "", location: "Graz", startDate: start, endDate: start)
        [a, b].forEach(context.insert)
        try context.save()

        XCTAssertNil(SportEvent.duplicate(title: a.title, sport: a.sport, startDate: a.startDate, excluding: a.id, in: context))
        b.title = "ausflug "
        XCTAssertEqual(SportEvent.duplicate(title: b.title, sport: b.sport, startDate: b.startDate, excluding: b.id, in: context)?.id, a.id)
    }
}
