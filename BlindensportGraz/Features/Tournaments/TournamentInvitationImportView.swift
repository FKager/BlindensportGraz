import SwiftUI
import SwiftData
import Combine

/// "Turnier aus Einladung erstellen" (user request) — lets an admin/coach
/// upload an invitation (.txt/.doc/.docx/.pdf) and have `AddTournamentView` open
/// prefilled from it instead of blank. See `TournamentInvitationImporter`
/// for the actual text/field extraction; this view is just the file picker
/// + progress/error UI around it.
///
/// Once a draft is extracted, this view's own body simply BECOMES
/// `AddTournamentView(currentUser:draft:)` — not a second, separately
/// presented sheet stacked on top of this one, which would risk the classic
/// SwiftUI "dismiss one sheet and present another in the same tick" timing
/// glitch. Since it's inline content of the sheet this view itself already
/// is, `AddTournamentView`'s own "Speichern"/"Abbrechen" (which call
/// `dismiss()`) close this whole sheet exactly the same way they would if
/// presented directly from TournamentsListView.
struct TournamentInvitationImportView: View {
    let currentUser: User?
    // Set when this view was opened by sharing a file into the app via the
    // system share sheet (BlindensportGrazShareExtension +
    // ShareExtensionBridge — user request), rather than the in-app "Datei
    // auswählen" button below. When set, processing starts immediately
    // instead of waiting for a tap, and the file is cleaned out of the
    // shared App Group container once this view is done with it (one-shot
    // hand-off, not a durable inbox — see ShareExtensionBridge.cleanup).
    var sharedFileURL: URL? = nil
    /// What the in-app button creates: "Turnier aus Einladung" on the
    /// Turniere tab, "Event aus Einladung" on the Events tab (user request
    /// 2026-12-04). A shared file ignores it and detects the kind instead.
    var kind: EventType.Behavior = .tournament
    @Environment(\.dismiss) private var dismiss
    @State private var showFileImporter = false
    @State private var isProcessing = false
    @State private var draft: TournamentDraft?
    @State private var errorMessage: String?
    @State private var didStartSharedImport = false
    /// A shared file taken for a Teilnehmerliste (user request 2026-12-18),
    /// and its text, kept to read it as an invitation after all.
    @State private var participantList: ParticipantList?
    @State private var sharedText: String?
    @Query private var eventTypes: [EventType]

    /// A shared file may be for any event (user request 2026-12-04); the
    /// in-app button on the Turniere tab is for tournaments.
    private var isShared: Bool { sharedFileURL != nil }

    var body: some View {
        if let participantList {
            ParticipantListImportView(list: participantList, currentUser: currentUser,
                                      onUseAsInvitation: { useListAsInvitation() })
        } else if let draft {
            // A shared invitation opens the form for its detected kind;
            // picking a type of the other kind there swaps the form,
            // keeping what was entered.
            if draft.behavior == .event {
                AddEventView(currentUser: currentUser, draft: draft,
                             onSwitchToTournament: isShared ? { self.draft = $0 } : nil)
            } else {
                AddTournamentView(currentUser: currentUser, draft: draft,
                                  onSwitchToEvent: isShared ? { self.draft = $0 } : nil)
            }
        } else {
            NavigationStack {
                VStack(spacing: Theme.Spacing.xl) {
                    Spacer()
                    HeroIcon(systemName: "doc.text.magnifyingglass", size: 48,
                             style: AnyShapeStyle(Theme.Palette.info))
                    Text(isShared ? "Veranstaltung aus Einladung erstellen"
                         : kind == .event ? "Event aus Einladung erstellen" : "Turnier aus Einladung erstellen")
                        .font(.title3.bold())
                    Text(isShared
                         ? "Einladung oder Teilnehmerliste? Das wird erkannt. Bei einer Einladung werden Art der Veranstaltung, Titel, Sportart, Ort und Zeitraum ausgefüllt und können danach noch angepasst werden."
                         : "Wähle eine Einladung als Text-, Word- (.doc, .docx) oder PDF-Datei. Titel, Sportart, Ort und Zeitraum werden automatisch ausgefüllt und können danach noch angepasst werden.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.Palette.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    if isProcessing {
                        ProgressView(isShared ? "Analysiere Datei …" : "Analysiere Einladung …")
                            .padding(.top)
                    } else {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Datei auswählen", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.Fill.info)
                        .padding(.top)
                    }
                    Spacer()
                }
                .padding()
                .navigationTitle("Aus Einladung")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { dismiss() }
                    }
                }
                .fileImporter(
                    isPresented: $showFileImporter,
                    allowedContentTypes: TournamentInvitationImporter.supportedContentTypes
                ) { result in
                    switch result {
                    case .failure(let error):
                        errorMessage = error.localizedDescription
                    case .success(let url):
                        process(url)
                    }
                }
                .alert("Import fehlgeschlagen", isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )) {
                    Button("OK") { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                }
                .task {
                    guard let sharedFileURL, !didStartSharedImport else { return }
                    didStartSharedImport = true
                    process(sharedFileURL)
                }
            }
        }
    }

    private func process(_ url: URL) {
        isProcessing = true
        Task {
            do {
                let allTypes = CatalogOptions.eventTypes(from: eventTypes)
                let isSharedFile = url == sharedFileURL
                if isSharedFile {
                    // A shared file may be a Teilnehmerliste instead of an invitation.
                    let file = try await TournamentInvitationImporter.read(fileAt: url)
                    let name = url.lastPathComponent
                    ShareExtensionBridge.cleanup(url)
                    if ParticipantListImporter.looksLikeList(text: file.text, fileName: name) {
                        let list = await ParticipantListImporter.list(fromText: file.text, fileName: name, fileData: file.data)
                        sharedText = file.text
                        isProcessing = false
                        participantList = list
                    } else {
                        let extracted = await TournamentInvitationImporter.draft(
                            fromText: file.text, fileName: name, fileData: file.data, eventTypes: allTypes)
                        isProcessing = false
                        draft = extracted
                    }
                    return
                }
                // From the Events tab: an event, with the best-fitting event type.
                let types = kind == .event ? allTypes.filter { $0.behavior == .event } : nil
                var extracted = try await TournamentInvitationImporter.draft(fromFileAt: url, eventTypes: types)
                if kind == .event, extracted.behavior != .event {
                    extracted.behavior = .event
                    extracted.eventType = ""
                }
                isProcessing = false
                draft = extracted
            } catch {
                if url == sharedFileURL { ShareExtensionBridge.cleanup(url) }
                isProcessing = false
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// The shared file was taken for a Teilnehmerliste but is an invitation.
    private func useListAsInvitation() {
        guard let list = participantList, let text = sharedText else { return }
        let allTypes = CatalogOptions.eventTypes(from: eventTypes)
        Task {
            let extracted = await TournamentInvitationImporter.draft(
                fromText: text, fileName: list.fileName, fileData: list.fileData, eventTypes: allTypes)
            participantList = nil
            draft = extracted
        }
    }
}
