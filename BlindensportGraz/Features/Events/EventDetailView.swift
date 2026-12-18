import SwiftUI
import SwiftData

struct EventDetailView: View {
      @Bindable var event: SportEvent
    let currentUser: User?
      @Environment(\.modelContext) private var modelContext
      @Query(sort: [SortDescriptor(\User.lastName), SortDescriptor(\User.firstName)]) private var allUsers: [User]
      @Query(sort: [SortDescriptor(\Member.lastName), SortDescriptor(\Member.firstName)]) private var allMembers: [Member]
      @Query private var approvals: [AccountApproval]
      // Detail screens open read-only. Only an admin or the root account gets
      // the "Bearbeiten" toolbar toggle that flips this true and unlocks the
      // editable sections (user request 2026-09-08). "Selbst anmelden" below
      // stays available to everyone — it's the viewer's own participation,
      // not event data.
      @State private var isEditing = false
    /// What's missing before leaving edit mode (an empty title); shown
    /// above "Fertig" and read out.
    @State private var formMessage: String?
    /// The title when editing began, put back if the screen is left with
    /// the title cleared (only "Fertig" checks it).
    @State private var titleBeforeEditing = ""

    /// What's missing before leaving edit mode, in German; nil if nothing.
    static func missingInput(title: String) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Bitte gib einen Titel ein.")
        }
        return nil
    }

    // Same name + Sportart + Zeitpunkt rule as AddEventView. Edits are bound
    // live, so like TrainingDetailView this warns instead of blocking.
    private var collidesWithExistingEvent: Bool {
        SportEvent.duplicate(title: event.title, sport: event.sport,
                             startDate: event.startDate, excluding: event.id,
                             in: modelContext) != nil
    }

    // Who may leave read-only mode: admins and the club's root account.
    var canEdit: Bool {
        (currentUser?.can(.clubManage) ?? false)
    }

    // Direct-membership toggle helpers — event.directMembers is a to-many
    // relationship, not a plain array like the old event.teams, so adding/
    // removing needs a real EventMembership insert/delete, not just array
    // mutation. Applied immediately on tap (like Anwesenheit toggles in
    // TrainingDetailView/TournamentDetailView), not deferred to "Fertig".
    private func directMembership(forUser id: UUID) -> EventMembership? {
        event.directMembers.first { $0.user?.id == id }
    }

    private func directMembership(forMember id: UUID) -> EventMembership? {
        event.directMembers.first { $0.member?.id == id }
    }

    private func toggleDirectUser(_ user: User) {
        if let existing = directMembership(forUser: user.id) {
            EventMembershipService.delete(existing, modelContext: modelContext)
        } else {
            let membership = EventMembership(user: user, event: event)
            modelContext.insert(membership)
            EventMembershipService.save(membership, modelContext: modelContext)
        }
    }

    private func toggleDirectMember(_ member: Member) {
        if let existing = directMembership(forMember: member.id) {
            EventMembershipService.delete(existing, modelContext: modelContext)
        } else {
            let membership = EventMembership(member: member, event: event)
            modelContext.insert(membership)
            EventMembershipService.save(membership, modelContext: modelContext)
        }
    }

    var body: some View {
        Form {
            EventImagesSection(images: event.images, currentUser: currentUser, onAdd: addImage, onDelete: deleteImage)
                .disabled(!isEditing)

            if isEditing {
                // Everything AddEventView asks for is editable here too, not
                // only the dates (user request 2026-12-05).
                if collidesWithExistingEvent {
                    Section {
                        Label("Ein anderer Eintrag hat bereits diesen Titel, diese Sportart und diesen Zeitpunkt. Bitte Titel oder Zeit ändern.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.warning)
                    }
                }
                Section(heading: "Event") {
                    StackedField(label: "Titel", text: $event.title)
                    EventTypePicker(selection: $event.eventType, behavior: .event)
                    SportPicker(selection: $event.sport, allowsNone: true)
                    StackedField(label: "Veranstaltungsort", text: $event.location)
                }
                EventAddressSection(event: event)
                // Dates were read-only here, so a saved event could never be
                // moved (user bug report 2026-12-02).
                Section(heading: "Zeit") {
                    DatePicker("Start", selection: $event.startDate,
                               displayedComponents: [.date, .hourAndMinute])
                    DatePicker("Ende", selection: $event.endDate, in: event.startDate...,
                               displayedComponents: [.date, .hourAndMinute])
                }
                .onChange(of: event.startDate) { _, newStart in
                    // Keep the end on or after the start when the start moves later.
                    if event.endDate < newStart { event.endDate = newStart }
                }
                Section(heading: "Notizen") {
                    StackedField(label: "Notizen", text: $event.notes, axis: .vertical)
                        .lineLimit(3...6)
                }
            } else {
                Section(heading: "Details") {
                    if !event.typeName.isEmpty {
                        LabeledContent("Art der Veranstaltung", value: event.typeName)
                    }
                    // Older plain events kept their type in `sport` (typeName
                    // shows it above), so a sport line only for typed events.
                    if !event.eventType.isEmpty, !event.sport.isEmpty {
                        LabeledContent("Sportart", value: event.sport)
                    }
                    if !event.location.isEmpty {
                        LabeledContent("Veranstaltungsort", value: event.location)
                    }
                    if !event.fullAddress.isEmpty {
                        LabeledContent("Adresse", value: event.fullAddress)
                    }
                    LabeledContent("Start", value: event.startDate.formatted(date: .long, time: .shortened))
                    LabeledContent("Ende", value: event.endDate.formatted(date: .long, time: .shortened))
                }
                if !event.notes.isEmpty {
                    Section(heading: "Notizen") {
                        Text(event.notes)
                    }
                }
            }

            if isEditing {
                if !allUsers.isEmpty || !allMembers.isEmpty {
                    Section(heading: "Mitglieder") {
                        if !allUsers.isEmpty {
                            Section(heading: "Registrierte Benutzer") {
                                ForEach(allUsers) { user in
                                    MemberSelectionRow(name: user.displayName, isSelected: directMembership(forUser: user.id) != nil) {
                                        toggleDirectUser(user)
                                    }
                                }
                            }
                        }
                        if !allMembers.isEmpty {
                            Section(heading: "Mitglieder ohne Konto") {
                                ForEach(allMembers) { member in
                                    MemberSelectionRow(name: member.fullName, isSelected: directMembership(forMember: member.id) != nil) {
                                        toggleDirectMember(member)
                                    }
                                }
                            }
                        }
                        Text("Keine Auswahl = für alle sichtbar")
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.secondary)
                    }
                }
            } else if !event.directMembers.isEmpty {
                Section(heading: "Mitglieder") {
                    ForEach(event.directMembers.sortedByLastName()) { membership in
                        Text(membership.displayName)
                    }
                }
            }

            // Invitation, Teilnehmerliste and other files (user request 2026-12-18).
            EventDocumentsSection(event: event, currentUser: currentUser)

            Section(heading: "Teilnehmer (\(event.participations.count))") {
                if event.participations.isEmpty {
                    Text("Noch keine Teilnehmer")
                          .foregroundStyle(Theme.Palette.secondary)
                  } else {
                     ForEach(event.participations.sorted { ($0.user.lastName, $0.user.firstName) < ($1.user.lastName, $1.user.firstName) }) { p in
                        HStack {
                            Text(p.user.displayName)
                            Spacer()
                            Text(p.status)
                                  .font(.caption)
                                  .foregroundStyle(Theme.Palette.secondary)
                           }
                      }

                       if let user = currentUser,
                           !event.participations.contains(where: { $0.user.id == user.id }) {
                        // GVSC-gated (account-tiers refactor, decision #6) —
                        // a logged-in user who isn't a GVSC member/coach/
                        // admin can view an Event's participant list but not
                        // self-register for it.
                        if user.hasGVSCPrivileges(approved: AccessPolicy.approvedMember(
                            for: user, roster: allMembers, approvals: approvals, users: allUsers) != nil) {
                            Button("Selbst anmelden") {
                                let participation = EventParticipation(user: user, event: event, status: "confirmed")
                                modelContext.insert(participation)
                                EventParticipationService.save(participation, modelContext: modelContext)
                               }
                        } else {
                            Text("Nur für Grazer VSC Mitglieder")
                                .font(.caption)
                                .foregroundStyle(Theme.Palette.secondary)
                        }
                       }
                  }
             }
            if isEditing {
                FormActionButtons(primaryTitle: "Fertig", cancelTitle: nil, message: formMessage,
                                  onPrimary: finishEditing)
            }
        }
        .navigationTitle(event.title)
        .toolbar {
            if canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Fertig" : "Bearbeiten") {
                        if isEditing { finishEditing() } else { startEditing() }
                    }
                }
            }
        }
        .onDisappear {
            if isEditing, Self.missingInput(title: event.title) != nil {
                event.title = titleBeforeEditing
            }
            SportEventService.save(event, modelContext: modelContext)
        }
    }

    private func addImage(_ data: Data) {
        let image = EventImage(imageData: data, uploadedBy: currentUser?.id.uuidString ?? "", event: event)
        modelContext.insert(image)
        EventImageService.save(image, modelContext: modelContext)
    }

    private func deleteImage(_ image: EventImage) {
        EventImageService.delete(image, modelContext: modelContext)
    }

    private func startEditing() {
        titleBeforeEditing = event.title
        // Otherwise the type picker would replace an old event's type,
        // still kept in `sport`, with the first catalog type.
        event.moveLegacyTypeOutOfSport()
        isEditing = true
    }

    /// Saves and leaves edit mode (bar button and the large one in the form).
    private func finishEditing() {
        if let missing = Self.missingInput(title: event.title) {
            formMessage = missing
            AccessibilityNotification.Announcement(missing).post()
            return
        }
        formMessage = nil
        SportEventService.save(event, modelContext: modelContext)
        isEditing = false
    }
}
