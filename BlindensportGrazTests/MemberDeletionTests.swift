import XCTest
import SwiftData
@testable import BlindensportGraz

/// Root deletes roster entries from the list or the detail; never while the
/// person is still in a team (user request 2026-12-06).
@MainActor
final class MemberDeletionTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppModelSchema.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: AppModelSchema.schema, configurations: [config]))
    }

    func testTheTeamsSomeoneIsInBlockDeletion() throws {
        let context = try makeContext()
        let member = Member(firstName: "Anna", lastName: "Muster")
        let torball = Team(name: "Torball 1", sport: "Torball")
        let goalball = Team(name: "Goalball", sport: "Goalball")
        [torball, goalball].forEach(context.insert)
        context.insert(member)
        context.insert(TeamMembership(member: member, team: torball))
        context.insert(TeamMembership(member: member, team: goalball, role: .coach))
        context.insert(TeamMembership(member: member, team: torball, role: .assistant))
        try context.save()

        XCTAssertEqual(MemberService.blockingTeams(of: member), ["Goalball", "Torball 1"])
        XCTAssertEqual(MemberService.DeletionError.inTeams(["Goalball", "Torball 1"]).errorDescription,
                       "Noch im Team Goalball, Torball 1. Bitte zuerst aus dem Team entfernen, dann löschen.")
    }

    func testSomeoneInNoTeamCanBeDeleted() throws {
        let context = try makeContext()
        let member = Member(firstName: "Ben", lastName: "Berg")
        context.insert(member)
        try context.save()
        XCTAssertEqual(MemberService.blockingTeams(of: member), [])
    }

    func testARefusalInTeamsNeverReachesTheServer() async throws {
        let context = try makeContext()
        let member = Member(firstName: "Anna", lastName: "Muster")
        let team = Team(name: "Torball 1", sport: "Torball")
        context.insert(team)
        context.insert(member)
        context.insert(TeamMembership(member: member, team: team))
        try context.save()

        var serverDeleted = false
        do {
            try await MemberService.delete(member, modelContext: context) { serverDeleted = true }
            XCTFail("deleted although in a team")
        } catch let error as MemberService.DeletionError {
            XCTAssertEqual(error, .inTeams(["Torball 1"]))
        }
        XCTAssertFalse(serverDeleted)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Member>()), 1)
    }
}
