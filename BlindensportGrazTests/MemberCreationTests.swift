import XCTest
import Contacts
@testable import BlindensportGraz

/// New roster entries need only a name; club fields only for Grazer VSC
/// members; an entry can become an iPhone contact (user request 2026-12-06).
@MainActor
final class MemberCreationTests: XCTestCase {
    func testOnlyTheNameIsRequired() {
        XCTAssertEqual(AddMemberView.missingInput(firstName: " ", lastName: "Muster"), "Bitte gib Vor- und Nachnamen ein.")
        XCTAssertEqual(AddMemberView.missingInput(firstName: "Anna", lastName: ""), "Bitte gib Vor- und Nachnamen ein.")
        XCTAssertNil(AddMemberView.missingInput(firstName: "Anna", lastName: "Muster"))
    }

    func testClubFieldsAreClearedForSomeoneWhoIsNoClubMember() {
        let member = Member(firstName: " Anna ", lastName: "Muster ", email: "anna@example.org",
                            memberNumber: "42", sportId: "St-1", svnr: "1234010180", memberOfGVSC: false)
        member.disabilityClass = "B1"
        member.membershipType = GVSCMembershipType.active
        member.consentPhotos = true
        member.prepareNewEntry()
        XCTAssertEqual(member.firstName, "Anna")
        XCTAssertEqual(member.lastName, "Muster")
        XCTAssertEqual(member.memberNumber, "")
        XCTAssertEqual(member.sportId, "")
        XCTAssertEqual(member.disabilityClass, "")
        XCTAssertEqual(member.membershipType, "")
        XCTAssertNil(member.consentPhotos)
        // Not club-specific: kept.
        XCTAssertEqual(member.email, "anna@example.org")
        XCTAssertEqual(member.svnr, "1234010180")
    }

    func testClubMembersKeepTheirClubFields() {
        let member = Member(firstName: "Ben", lastName: "Berg", memberNumber: "42", memberOfGVSC: true)
        member.disabilityClass = "B2"
        member.prepareNewEntry()
        XCTAssertEqual(member.memberNumber, "42")
        XCTAssertEqual(member.disabilityClass, "B2")
    }

    func testContactCarriesNameAddressAndPhonesButNoProtectedData() {
        let member = Member(firstName: "Anna", lastName: "Muster", street: "Hauptplatz 1", zip: "8010", city: "Graz",
                            country: "Österreich", email: "anna@example.org", phone: "0316 123",
                            notes: "privat", title: "Mag.", birthDate: .now, svnr: "1234010180",
                            iban: "AT611904300234573201", memberOfGVSC: true)
        member.mobile = "0664 1234"
        let contact = MemberContact.contact(for: member)
        XCTAssertEqual(contact.givenName, "Anna")
        XCTAssertEqual(contact.familyName, "Muster")
        XCTAssertEqual(contact.namePrefix, "Mag.")
        XCTAssertEqual(contact.organizationName, "Grazer VSC")
        XCTAssertEqual(contact.emailAddresses.map { $0.value as String }, ["anna@example.org"])
        XCTAssertEqual(contact.phoneNumbers.map(\.value.stringValue), ["0316 123", "0664 1234"])
        XCTAssertEqual(contact.postalAddresses.first?.value.city, "Graz")
        XCTAssertEqual(contact.postalAddresses.first?.value.postalCode, "8010")
        XCTAssertNil(contact.birthday)
        XCTAssertEqual(contact.note, "")
    }

    func testContactOfANonMemberWithOnlyANameHasNothingElse() {
        let contact = MemberContact.contact(for: Member(firstName: "Anna", lastName: "Muster", memberOfGVSC: false))
        XCTAssertEqual(contact.organizationName, "")
        XCTAssertTrue(contact.emailAddresses.isEmpty)
        XCTAssertTrue(contact.phoneNumbers.isEmpty)
        XCTAssertTrue(contact.postalAddresses.isEmpty)
    }
}
