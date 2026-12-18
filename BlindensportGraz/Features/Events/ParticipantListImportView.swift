import SwiftUI
import SwiftData

/// A Teilnehmerliste shared into the app (user request 2026-12-18): pick
/// the event (suggested from the list's days and title), review the names
/// matched against the roster, then "Übernehmen" — see
/// `ParticipantListImport.apply` for what is saved.
struct ParticipantListImportView: View {
    let list: ParticipantList
    let currentUser: User?
    /// Reads the file as an invitation instead, when it was taken for a list by mistake.
    var onUseAsInvitation: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var events: [SportEvent]
    @Query private var users: [User]
    @Query private var members: [Member]
    @Query private var teams: [Team]

    @State private var eventID: UUID?
    @State private var suggestedID: UUID?
    @State private var rows: [ParticipantListRow] = []
    @State private var didSuggest = false
    @State private var formMessage: String?
    @State private var result: ParticipantListResult?

    private var listedEvents: [SportEvent] { ParticipantListImport.listedEvents(events) }
    private var event: SportEvent? { listedEvents.first { $0.id == eventID } }
    private var canCreateMembers: Bool { currentUser?.can(.membersManage) == true }

    var body: some View {
        NavigationStack {
            Form {
                FormTitleHeader(title: "Teilnehmerliste")
                Section {
                    LabeledContent("Datei", value: list.fileName)
                    if let onUseAsInvitation {
                        Button("Stattdessen als Einladung verwenden", action: onUseAsInvitation)
                    }
                }
                Section {
                    Picker("Veranstaltung", selection: $eventID) {
                        Text("Bitte wählen").tag(UUID?.none)
                        ForEach(listedEvents) { event in
                            Text(label(for: event)).tag(UUID?.some(event.id))
                        }
                    }
                } header: {
                    SectionHeading("Veranstaltung")
                } footer: {
                    Text(eventFooter)
                        .foregroundStyle(Theme.Palette.secondary)
                }
                if let event {
                    participantsSection(for: event)
                    Section {
                        Text(documentNote)
                            .foregroundStyle(Theme.Palette.secondary)
                    }
                }
                FormActionButtons(primaryTitle: "Übernehmen", cancelTitle: "Abbrechen", message: formMessage,
                                  onPrimary: attemptApply, onCancel: { dismiss() })
            }
            .navigationTitle("Teilnehmerliste")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard !didSuggest else { return }
                didSuggest = true
                suggestedID = ParticipantListImport.suggestedEvent(for: list, in: events)?.id
                eventID = suggestedID
                updateRows()
            }
            .onChange(of: eventID) { _, _ in updateRows() }
            .alert("Teilnehmerliste übernommen", isPresented: Binding(
                get: { result != nil },
                set: { if !$0 { result = nil; dismiss() } }
            )) {
                Button("OK") { result = nil; dismiss() }
            } message: {
                Text(result.map(summary) ?? "")
            }
        }
    }

    @ViewBuilder
    private func participantsSection(for event: SportEvent) -> some View {
        Section {
            if rows.isEmpty {
                Text("In der Datei wurden keine Namen gefunden.")
                    .foregroundStyle(Theme.Palette.secondary)
            }
            ForEach($rows) { $row in
                Toggle(isOn: $row.include) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name.fullName)
                        Text(status(of: row))
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.secondary)
                    }
                }
                .disabled(row.alreadyThere || (row.isNew && !canCreateMembers))
                .swipeActions {
                    if row.isNew && canCreateMembers {
                        Button("Vor- und Nachname tauschen") { row.name = row.name.swapped }
                            .tint(Theme.Fill.info)
                    }
                }
                .accessibilityActions {
                    if row.isNew && canCreateMembers {
                        Button("Vor- und Nachname tauschen") { row.name = row.name.swapped }
                    }
                }
            }
        } header: {
            SectionHeading("Teilnehmer:innen (\(rows.count))")
        } footer: {
            Text(event.kind == "event"
                 ? "Die Angehakten werden als Mitglieder des Events eingetragen."
                 : "Die Angehakten werden als anwesend eingetragen. Wer in keinem Team des Turniers ist, kommt dafür ins Team „\(TeamService.catchAllTeamName)“.")
                .foregroundStyle(Theme.Palette.secondary)
        }
    }

    private func label(for event: SportEvent) -> String {
        let kind = event.kind == "tournament" ? "Turnier" : "Event"
        return "\(event.title), \(event.startDate.formatted(date: .abbreviated, time: .omitted)) (\(kind))"
    }

    private var eventFooter: String {
        if eventID != nil, eventID == suggestedID {
            return "Vorgeschlagen nach Datum und Titel der Liste. Bei Bedarf eine andere Veranstaltung wählen."
        }
        if suggestedID == nil {
            return "Keine passende Veranstaltung gefunden. Bitte eine wählen."
        }
        return "Die Liste wird dieser Veranstaltung zugeordnet."
    }

    private func status(of row: ParticipantListRow) -> String {
        if row.alreadyThere {
            return event?.kind == "event" ? "Bereits eingetragen" : "Bereits als anwesend eingetragen"
        }
        switch row.person {
        case .user, .member:
            return "Im Verein vorhanden"
        case .new:
            guard canCreateMembers else { return "Nicht im Verein – nur Admins können neue Mitglieder anlegen" }
            return "Neu – wird angelegt: Vorname \(row.name.firstName), Nachname \(row.name.lastName)"
        }
    }

    private var documentNote: String {
        guard let data = list.fileData, currentUser?.can(.eventsManage) == true else {
            return "Die Datei wird nicht als Dokument gespeichert."
        }
        if let problem = TournamentInvitation.attachmentProblem(fileName: list.fileName, size: data.count) {
            return "Die Datei wird nicht als Dokument gespeichert: \(problem)"
        }
        return "Die Datei wird bei der Veranstaltung unter „Dokumente“ gespeichert."
    }

    /// New rows start unticked when they can't be created; ticks survive a change of event.
    private func updateRows() {
        guard let event else {
            rows = []
            return
        }
        let unticked = Set(rows.filter { !$0.include }.map(\.name.key))
        rows = ParticipantListImport.rows(for: list.names, event: event, users: users, members: members).map { row in
            var row = row
            row.include = !row.alreadyThere && !unticked.contains(row.name.key) && (!row.isNew || canCreateMembers)
            return row
        }
    }

    /// "Übernehmen" is never greyed out: it says what's missing instead.
    private func attemptApply() {
        guard let event else {
            formMessage = String(localized: "Bitte wähle die Veranstaltung.")
            AccessibilityNotification.Announcement(formMessage ?? "").post()
            return
        }
        formMessage = nil
        result = ParticipantListImport.apply(rows, to: event, list: list, currentUser: currentUser,
                                             teams: teams, modelContext: modelContext)
    }

    private func summary(_ result: ParticipantListResult) -> String {
        var parts = ["\(result.added) Person(en) übernommen"]
        if result.created > 0 { parts.append("\(result.created) davon neu im Verein angelegt") }
        if result.skippedNew > 0 { parts.append("\(result.skippedNew) nicht angelegt (nur Admins)") }
        parts.append(result.documentSaved ? "Datei unter „Dokumente“ gespeichert" : "Datei nicht gespeichert")
        return parts.joined(separator: ", ") + "."
    }
}
