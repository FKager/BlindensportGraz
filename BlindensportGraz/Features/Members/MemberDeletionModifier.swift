import SwiftUI
import SwiftData

/// Deleting a roster entry, shared by the list's swipe and the detail's
/// button (root only, user request 2026-12-06): set `member` to ask. Someone
/// still in a team gets "Löschen nicht möglich" naming the teams instead of
/// the question; otherwise "Mitglied löschen?" with Löschen / Abbrechen.
struct MemberDeletionModifier: ViewModifier {
    @Binding var member: Member?
    /// Runs once the server has deleted it, before the local copy goes.
    let onDeleted: () -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage: String?

    private var blockingTeams: [String] {
        member.map(MemberService.blockingTeams(of:)) ?? []
    }

    private var confirmationShown: Binding<Bool> {
        Binding(get: { member != nil && blockingTeams.isEmpty }, set: { if !$0 { member = nil } })
    }

    private var blockedShown: Binding<Bool> {
        Binding(get: { member != nil && !blockingTeams.isEmpty }, set: { if !$0 { member = nil } })
    }

    func body(content: Content) -> some View {
        content
            .alert("Mitglied löschen?", isPresented: confirmationShown, presenting: member) { member in
                Button("Löschen", role: .destructive) { delete(member) }
                Button("Abbrechen", role: .cancel) {}
            } message: { member in
                Text("„\(member.fullName)“ wird endgültig aus der Vereinskartei entfernt, mit den geschützten Daten. Das kann nicht rückgängig gemacht werden.")
            }
            .alert("Löschen nicht möglich", isPresented: blockedShown, presenting: member) { _ in
                Button("OK", role: .cancel) {}
            } message: { _ in
                Text(MemberService.DeletionError.inTeams(blockingTeams).errorDescription ?? "")
            }
            .alert("Löschen nicht möglich", isPresented: Binding(isPresent: $errorMessage)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private func delete(_ target: Member) {
        Task {
            do {
                try await MemberService.delete(target, modelContext: modelContext, onServerDeleted: onDeleted)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

extension View {
    /// See `MemberDeletionModifier`.
    func memberDeletion(_ member: Binding<Member?>, onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(MemberDeletionModifier(member: member, onDeleted: onDeleted))
    }
}
