import Foundation
import SwiftData
import Supabase

/// Roster edits — one of audit.md's two explicitly-prioritized areas for
/// visible failure signaling (alongside role changes), since a silently
/// failed roster save is real club-member data loss. Sensitive fields go to
/// `member_private` (`MemberPrivateSync`), the rest to `members`/`member_contacts`.
@MainActor
enum MemberService {
    @discardableResult
    static func save(_ member: Member, modelContext: ModelContext) -> Bool {
        PersistenceService.saveAndPush(modelContext: modelContext, modelName: "Member",
                                        failureMessage: "Mitglied konnte nicht gespeichert werden.") {
            SupabaseSync.shared.pushMember(member)
            MemberPrivateSync.push([member])
        }
    }

    /// Batch variant for `MemberImportExport`'s roster import — one save for
    /// potentially dozens of rows (the file's own doc comment: "importing a
    /// real club spreadsheet can create dozens of entries at once"), not one
    /// save per row, then pushes every touched member only on save success.
    @discardableResult
    static func saveBatch(_ members: [Member], modelContext: ModelContext) -> Bool {
        PersistenceService.saveAndPush(modelContext: modelContext, modelName: "Member (batch)",
                                        failureMessage: "Mitglieder-Import konnte nicht gespeichert werden.") {
            for member in members {
                SupabaseSync.shared.pushMember(member)
            }
            MemberPrivateSync.push(members)
        }
    }

    /// Notes on this device that the GVSC application was sent. Local only:
    /// the server already set `gvsc_applied_at` (`mark_gvsc_application`),
    /// and a member sending their own application may not write `members`.
    @discardableResult
    static func recordApplicationSent(_ member: Member, at date: Date = .now, modelContext: ModelContext) -> Bool {
        member.gvscAppliedAt = date
        return PersistenceService.runAndSignal(operation: { try modelContext.save() }, modelName: "Member (GVSC sent)",
                                               failureMessage: "Das Sendedatum konnte nicht gespeichert werden.",
                                               onSuccess: {})
    }

    /// The teams an entry is still in, by name. Deleting is refused while
    /// there are any, so attendance and PRAE amounts are never removed with
    /// it (user request 2026-12-06).
    static func blockingTeams(of member: Member) -> [String] {
        Set(member.teamMemberships.map(\.team.name)).sorted()
    }

    nonisolated enum DeletionError: LocalizedError, Equatable {
        case inTeams([String])
        case failed

        var errorDescription: String? {
            switch self {
            case .inTeams(let teams):
                return String(localized: "Noch im Team \(teams.joined(separator: ", ")). Bitte zuerst aus dem Team entfernen, dann löschen.")
            case .failed:
                return String(localized: "Löschen hat nicht geklappt. Dafür braucht es eine Internetverbindung und das Root-Konto.")
            }
        }
    }

    /// Removes an entry for good (root only, `delete_member`, the only way
    /// to delete a member). Refused while it is in a team, here and on the
    /// server. Needs a connection, unlike the outbox-backed writes; the local
    /// copy goes only once the server has agreed.
    /// `onServerDeleted` runs once the server has removed it and before the
    /// local copy goes, so a screen showing it can stop reading it first.
    static func delete(_ member: Member, modelContext: ModelContext,
                       onServerDeleted: () -> Void = {}) async throws {
        let teams = blockingTeams(of: member)
        guard teams.isEmpty else { throw DeletionError.inTeams(teams) }
        nonisolated struct Params: Encodable { let target: UUID; let confirm_name: String }
        do {
            try await SupabaseClientSingleton.shared.client
                .rpc("delete_member", params: Params(target: member.id,
                                                     confirm_name: "\(member.firstName) \(member.lastName)"))
                .execute()
        } catch let error as PostgrestError where error.hint == "member_in_team" {
            // Another device put them in a team since the last sync.
            throw DeletionError.inTeams((error.detail ?? "").components(separatedBy: ", ").filter { !$0.isEmpty })
        } catch {
            throw DeletionError.failed
        }
        onServerDeleted()
        modelContext.delete(member)
        PersistenceService.deleteAndPush(modelContext: modelContext, modelName: "Member",
                                         failureMessage: "Mitglied konnte nicht gelöscht werden.") {}
    }
}
