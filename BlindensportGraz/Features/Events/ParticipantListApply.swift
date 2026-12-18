import Foundation
import SwiftData

/// One person of a shared Teilnehmerliste, matched against the roster.
struct ParticipantListRow: Identifiable {
    enum Person {
        case user(User)
        case member(Member)
        case new
    }

    let id = UUID()
    var name: ParticipantName
    var person: Person
    var include = true
    /// Already a member of the event, or marked present: nothing to do.
    var alreadyThere = false

    var isNew: Bool {
        if case .new = person { return true }
        return false
    }
}

/// What saving a Teilnehmerliste did, for the closing message.
struct ParticipantListResult: Equatable {
    var added = 0
    var created = 0
    var skippedNew = 0
    var documentSaved = false
}

/// Matching a shared Teilnehmerliste with the roster and an event, and
/// saving it (user request 2026-12-18): an event gets everyone as an event
/// member; a tournament gets everyone marked present, and whoever is in none
/// of its teams joins the team "Blindensport Graz" first, like
/// AddNewEventMemberView. People not in the roster are created as members
/// (not GVSC), if the user may (members.manage). The file is kept as one of
/// the event's documents.
@MainActor
enum ParticipantListImport {
    /// Events and tournaments, newest first: what a list can belong to.
    static func listedEvents(_ events: [SportEvent]) -> [SportEvent] {
        events.filter { $0.kind == "event" || $0.kind == "tournament" }
            .sorted { $0.startDate > $1.startDate }
    }

    /// The event the list most likely belongs to: one of its days falls in
    /// the event (10 points), words of its title appear in the event's title
    /// (2 each). Nil when nothing fits.
    static func suggestedEvent(for list: ParticipantList, in events: [SportEvent],
                               calendar: Calendar = ActivityOverview.clubCalendar) -> SportEvent? {
        let titleWords = significantWords(list.title)
        var best: (event: SportEvent, score: Int)?
        for event in listedEvents(events) {
            let first = calendar.startOfDay(for: event.startDate)
            let last = calendar.startOfDay(for: max(event.endDate, event.startDate))
            var score = 0
            if list.dates.contains(where: { (first...last).contains(calendar.startOfDay(for: $0)) }) { score += 10 }
            score += 2 * significantWords(event.title).intersection(titleWords).count
            if score > (best?.score ?? 0) { best = (event, score) }
        }
        return best?.event
    }

    private static func significantWords(_ text: String) -> Set<String> {
        Set(ParticipantListImporter.key(text).split(separator: " ").map(String.init).filter { $0.count >= 4 })
    }

    /// The list's names matched against the roster, and whether each is
    /// already at `event`. If the matched names mostly have the family name
    /// first, the new ones are turned round the same way.
    static func rows(for names: [ParticipantName], event: SportEvent,
                     users: [User], members: [Member]) -> [ParticipantListRow] {
        var userByKey: [String: User] = [:]
        for user in users { userByKey[key(user.firstName, user.lastName)] = userByKey[key(user.firstName, user.lastName)] ?? user }
        var memberByKey: [String: Member] = [:]
        for member in members { memberByKey[key(member.firstName, member.lastName)] = memberByKey[key(member.firstName, member.lastName)] ?? member }
        let present = keysAtEvent(event)

        var straight = 0
        var reversed = 0
        var rows = names.map { name -> ParticipantListRow in
            let nameKey = name.key
            let person: ParticipantListRow.Person
            var lastName: String?
            if let user = userByKey[nameKey] {
                person = .user(user)
                lastName = user.lastName
            } else if let member = memberByKey[nameKey] {
                person = .member(member)
                lastName = member.lastName
            } else {
                person = .new
            }
            if let lastName {
                let rosterLast = ParticipantListImporter.key(lastName)
                if ParticipantListImporter.key(name.lastName) == rosterLast { straight += 1 }
                else if ParticipantListImporter.key(name.firstName) == rosterLast { reversed += 1 }
            }
            return ParticipantListRow(name: name, person: person, alreadyThere: present.contains(nameKey))
        }
        if reversed > straight {
            for index in rows.indices where rows[index].isNew { rows[index].name = rows[index].name.swapped }
        }
        return rows
    }

    private static func key(_ first: String, _ last: String) -> String {
        ParticipantListImporter.key(first + " " + last)
    }

    /// Who is at the event already: event members (events), people marked
    /// present (tournaments).
    private static func keysAtEvent(_ event: SportEvent) -> Set<String> {
        if event.kind == "event" {
            return Set(event.directMembers.map { key($0.firstName, $0.lastName) })
        }
        return Set(event.attendances.filter(\.attended).map { key($0.membership.firstName, $0.membership.lastName) })
    }

    /// Saves the ticked rows at `event` and keeps the file as a document.
    static func apply(_ rows: [ParticipantListRow], to event: SportEvent, list: ParticipantList,
                      currentUser: User?, teams: [Team], modelContext: ModelContext) -> ParticipantListResult {
        var result = ParticipantListResult()
        let canCreateMembers = currentUser?.can(.membersManage) == true
        let isEvent = event.kind == "event"
        var catchAllTeam: Team?
        var teamsChanged = false

        for row in rows where row.include && !row.alreadyThere {
            let rowKey = row.name.key
            if !isEvent, let membership = event.teams.flatMap(\.memberships)
                .first(where: { key($0.firstName, $0.lastName) == rowKey }) {
                AttendanceService.setAttended(true, for: membership, at: event, modelContext: modelContext)
                result.added += 1
                continue
            }
            var user: User?
            var member: Member?
            switch row.person {
            case .user(let found): user = found
            case .member(let found): member = found
            case .new:
                guard canCreateMembers else {
                    result.skippedNew += 1
                    continue
                }
                let created = Member(firstName: row.name.firstName, lastName: row.name.lastName, memberOfGVSC: false)
                modelContext.insert(created)
                MemberService.save(created, modelContext: modelContext)
                member = created
                result.created += 1
            }
            if isEvent {
                let membership = EventMembership(user: user, member: member, event: event)
                modelContext.insert(membership)
                EventMembershipService.save(membership, modelContext: modelContext)
            } else {
                let team = catchAllTeam ?? TeamService.catchAllTeam(in: teams, modelContext: modelContext)
                catchAllTeam = team
                let membership = team.memberships.first { existing in
                    (user != nil && existing.user?.id == user?.id) || (member != nil && existing.member?.id == member?.id)
                } ?? {
                    let created = TeamMembership(user: user, member: member, team: team, role: .player)
                    modelContext.insert(created)
                    TeamMembershipService.save(created, modelContext: modelContext)
                    return created
                }()
                if !event.teams.contains(where: { $0.id == team.id }) {
                    event.teams.append(team)
                    teamsChanged = true
                }
                AttendanceService.setAttended(true, for: membership, at: event, modelContext: modelContext)
            }
            result.added += 1
        }
        if teamsChanged {
            if let tournament = event as? Tournament {
                TournamentService.save(tournament, modelContext: modelContext)
            } else {
                SportEventService.save(event, modelContext: modelContext)
            }
        }
        if let data = list.fileData, currentUser?.can(.eventsManage) == true,
           TournamentInvitation.attachmentProblem(fileName: list.fileName, size: data.count) == nil {
            result.documentSaved = TournamentInvitationService.add(
                to: event, data: data, fileName: list.fileName,
                uploadedBy: currentUser?.id.uuidString ?? "", modelContext: modelContext) != nil
        }
        return result
    }
}
