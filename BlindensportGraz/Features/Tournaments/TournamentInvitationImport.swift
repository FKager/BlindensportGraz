import Foundation
import PDFKit
import ZIPFoundation
import UniformTypeIdentifiers
import FoundationModels

/// Prefilled values for a new `Tournament`, produced by
/// `TournamentInvitationImporter` from an uploaded invitation file — see
/// `TournamentInvitationImportView` ("Turnier aus
/// Einladung erstellen" button on `TournamentsListView`, user request).
/// Plain struct, not a model: only ever used to seed `AddTournamentView`'s
/// `@State` on creation — nothing here is ever saved without the user
/// reviewing/editing the normal form first, same as every other manually
/// created Tournament.
nonisolated struct TournamentDraft: Identifiable {
    let id = UUID()
    var title: String = ""
    var sport: String = "Torball"
    var location: String = ""
    var street: String = ""
    var zip: String = ""
    var city: String = ""
    var country: String = ""
    var startDate: Date = Date()
    var endDate: Date = Date().addingTimeInterval(86400)
    var maxTeams: Int = 8
    var notes: String = ""
    /// False when the invitation had no recognisable tournament date — the
    /// form then warns instead of silently showing today's date.
    var datesFound = true
    /// The imported invitation itself, kept as the new tournament's
    /// Einladung on save (admins only — see AddTournamentView).
    var sourceFileName: String = ""
    var sourceFileData: Data?
    /// The event type to preselect and whether the form is the tournament
    /// or the event one; set by `InvitationEventTypeDetector` for a shared
    /// file, changeable in the form (user request 2026-12-04).
    var eventType: String = ""
    var behavior: EventType.Behavior = .tournament
    /// True when the invitation named a sport; otherwise `sport` is only the
    /// tournament default and the event form starts without a sport.
    var sportFound = false
    /// What was picked in one form, kept when switching to the other kind
    /// and back: teams (tournament), people and Uhrzeit (event).
    var teamIDs: Set<UUID> = []
    var userIDs: Set<UUID> = []
    var memberIDs: Set<UUID> = []
    var includesTime = false
}

nonisolated enum TournamentInvitationError: LocalizedError {
    case unsupportedFileType
    case couldNotReadFile
    case passwordProtected
    case emptyDocument
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .fileTooLarge:
            return "Die Datei ist zu groß zum Einlesen (höchstens 50 MB)."
        case .unsupportedFileType:
            return "Dieser Dateityp wird nicht unterstützt. Bitte Text, Word (.doc oder .docx), Excel (.xlsx) oder PDF verwenden."
        case .couldNotReadFile:
            return "Die Datei konnte nicht gelesen werden."
        case .passwordProtected:
            return "Das Word-Dokument ist passwortgeschützt. Bitte ohne Kennwort speichern und erneut versuchen."
        case .emptyDocument:
            return "In der Datei wurde kein Text gefunden."
        }
    }
}

/// Extracts a best-effort `TournamentDraft` from an uploaded invitation
/// document (.txt/.doc/.docx/.pdf). Two independent stages:
///
/// 1. **Text extraction** (`extractText`) — format-specific, always runs:
///    plain read for .txt, PDFKit for .pdf, and a minimal tag-stripping walk
///    over `word/document.xml` for .docx (via ZIPFoundation — the same
///    zip-reading dependency/pattern this codebase already uses for .xlsx
///    template patching, see KostZExport/PraeExport's `Archive(url:
///    accessMode:)` + `extract(entry:)` usage).
/// 2. **Field extraction** (`draft(fromText:)`) — tries Apple Intelligence
///    (iOS 26's on-device Foundation Models framework, `@Generable`/
///    `LanguageModelSession`) first, but ONLY when `SystemLanguageModel`
///    reports `.available` on this specific device (Apple Intelligence is
///    hardware-gated — plenty of club members' phones won't have it, or
///    won't have the toggle on). Any device without that, or any failure
///    from the model itself, falls through to a fully deterministic
///    `NSDataDetector` (dates, addresses) + keyword-matching (against
///    `Sport.knownRawValues`) heuristic — no network, works identically on
///    every iOS 26 device. Whichever path runs, the result is ALWAYS just a
///    starting point: `AddTournamentView` opens with every field still
///    editable, nothing is saved until the user reviews and taps
///    "Speichern", same as manually creating a tournament.
nonisolated enum TournamentInvitationImporter {
    static let supportedContentTypes: [UTType] = [
        .plainText,
        .pdf,
        UTType(filenameExtension: "docx") ?? .data,
        UTType(filenameExtension: "doc") ?? .data
    ]

    /// `@concurrent`: PDF/.docx text extraction is synchronous and can be
    /// slow for large files, so it runs off the main actor (the app target
    /// defaults to MainActor isolation).
    ///
    /// With `eventTypes` (the club's types), the draft also says whether the
    /// invitation is for a tournament or another event; without, it stays a
    /// tournament (the in-app "Turnier aus Einladung" button).
    @concurrent
    static func draft(fromFileAt url: URL,
                      eventTypes: [(name: String, behavior: EventType.Behavior)]? = nil) async throws -> TournamentDraft {
        let file = try await read(fileAt: url)
        return await draft(fromText: file.text, fileName: url.lastPathComponent, fileData: file.data,
                           eventTypes: eventTypes)
    }

    /// The file's text and bytes, read once: a shared file is then taken
    /// for a Teilnehmerliste or an invitation (ParticipantListImporter).
    @concurrent
    static func read(fileAt url: URL) async throws -> (text: String, data: Data?) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxFileBytes {
            throw TournamentInvitationError.fileTooLarge
        }
        let text = try extractText(from: url)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TournamentInvitationError.emptyDocument
        }
        return (text, try? Data(contentsOf: url))
    }

    /// The draft for an already read invitation, keeping the file to save
    /// it as the new event's first document.
    static func draft(fromText text: String, fileName: String, fileData: Data?,
                      eventTypes: [(name: String, behavior: EventType.Behavior)]?) async -> TournamentDraft {
        var result = await draft(fromText: text)
        if let eventTypes {
            let detected = InvitationEventTypeDetector.detect(title: result.title, text: text, types: eventTypes)
            result.eventType = detected.typeName
            result.behavior = detected.behavior
        }
        result.sourceFileName = fileName
        result.sourceFileData = fileData
        return result
    }

    // MARK: - Text extraction

    /// The largest invitation file read at all; files come from outside
    /// (mail from other clubs), so nothing is read whole without a limit.
    static let maxFileBytes = 50 * 1024 * 1024
    /// The largest unpacked `word/document.xml`: a .docx is a zip, and a
    /// small crafted one can unpack to gigabytes and crash the app.
    static let maxDocumentXMLBytes = 20 * 1024 * 1024

    static func extractText(from url: URL, maxDocumentXMLBytes: Int = maxDocumentXMLBytes) throws -> String {
        switch url.pathExtension.lowercased() {
        case "txt":
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
            if let text = try? String(contentsOf: url, encoding: .isoLatin1) { return text }
            throw TournamentInvitationError.couldNotReadFile
        case "pdf":
            return try extractPDFText(from: url)
        case "docx":
            return try extractDocxText(from: url, maxBytes: maxDocumentXMLBytes)
        case "doc":
            return try extractDocText(from: url)
        case "xlsx":
            // A shared Teilnehmerliste is often an Excel file.
            do {
                return try XLSXTextExtractor.text(fromFileAt: url, maxBytes: maxDocumentXMLBytes)
            } catch XLSXTextExtractor.ExtractionError.tooLarge {
                throw TournamentInvitationError.fileTooLarge
            } catch {
                throw TournamentInvitationError.couldNotReadFile
            }
        default:
            throw TournamentInvitationError.unsupportedFileType
        }
    }

    private static func extractPDFText(from url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw TournamentInvitationError.couldNotReadFile
        }
        var text = ""
        for index in 0..<document.pageCount {
            if let page = document.page(at: index), let pageText = page.string {
                text += pageText + "\n"
            }
        }
        return text
    }

    /// Legacy binary Word 97–2003 — see `WordDocTextExtractor`.
    private static func extractDocText(from url: URL) throws -> String {
        do {
            return try WordDocTextExtractor.text(fromFileAt: url)
        } catch WordDocTextExtractor.ExtractionError.encrypted {
            throw TournamentInvitationError.passwordProtected
        } catch {
            throw TournamentInvitationError.couldNotReadFile
        }
    }

    private static func extractDocxText(from url: URL, maxBytes: Int) throws -> String {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil),
              let entry = archive["word/document.xml"] else {
            throw TournamentInvitationError.couldNotReadFile
        }
        // The size in the zip directory can lie, so the unpacked bytes are counted too.
        guard entry.uncompressedSize <= UInt64(maxBytes) else { throw TournamentInvitationError.fileTooLarge }
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= maxBytes else { throw TournamentInvitationError.fileTooLarge }
            data.append(chunk)
        }
        guard let xml = String(data: data, encoding: .utf8) else {
            throw TournamentInvitationError.couldNotReadFile
        }
        return plainText(fromDocumentXML: xml)
    }

    /// Word's `document.xml` only ever carries visible text inside `<w:t>`
    /// runs — every other element (styling, run/paragraph properties, table
    /// grid structure) holds no freeform text of its own. So: turn the XML's
    /// paragraph/line/tab markers into real whitespace first, then strip
    /// every remaining tag — what's left is exactly the document's visible
    /// text, no per-tag special-casing or a full XML parser needed. Matches
    /// this codebase's existing "minimal string-level XML handling"
    /// convention for template files (see KostZExport/PraeExport).
    private static func plainText(fromDocumentXML xml: String) -> String {
        var normalized = xml
            .replacingOccurrences(of: "</w:p>", with: "\n")
            .replacingOccurrences(of: "<w:tab/>", with: "\t")
            .replacingOccurrences(of: "<w:br/>", with: "\n")
            .replacingOccurrences(of: "<w:br />", with: "\n")

        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(normalized.startIndex..., in: normalized)
            normalized = regex.stringByReplacingMatches(in: normalized, range: range, withTemplate: "")
        }

        return normalized
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    // MARK: - Field extraction

    static func draft(fromText text: String) async -> TournamentDraft {
        if let aiDraft = await appleIntelligenceDraft(fromText: text) {
            return aiDraft
        }
        return heuristicDraft(fromText: text)
    }

    // MARK: Apple Intelligence path

    @Generable
    fileprivate struct InvitationExtraction {
        @Guide(description: "The event's title exactly as the document writes it — usually the heading under 'Einladung' or 'Ausschreibung' — without an 'Einladung zum/zur' or 'Ausschreibung' prefix. The event may be a tournament, a course, a camp or anything else: never call it a tournament unless the document does. Empty string if unclear.")
        var title: String
        @Guide(description: "The sport, e.g. Torball, Goalball, Blindenfußball, Showdown, Judo, Leichtathletik, Schwimmen, Ski (also Langlauf, Schilanglauf), Radfahren. 'Blindensport' is no sport. Empty string if not mentioned — never guess.")
        var sport: String
        @Guide(description: "Venue/hall or place name, e.g. 'Sporthalle Eggenberg' or what follows 'Ort:'. Empty string if not mentioned.")
        var location: String
        @Guide(description: "Street and house number of the venue's (or the lodging's) postal address, without postcode and city. Not the address registrations are sent to. Empty string if not mentioned.")
        var street: String
        @Guide(description: "Postal code of the venue's postal address. Empty string if not mentioned.")
        var zip: String
        @Guide(description: "City of the venue's postal address. Empty string if not mentioned.")
        var city: String
        @Guide(description: "Country of the venue's postal address. Empty string if not mentioned — never guess.")
        var country: String
        @Guide(description: "Start of the event, ISO 8601 YYYY-MM-DD: the arrival day (Anreise/Ankunft) if the invitation names one, otherwise the first playing day. NOT the registration deadline (Anmeldeschluss, Meldeschluss, Nennschluss), payment deadline, hotel booking date or the date the letter was written. Empty string if not mentioned.")
        var startDate: String
        @Guide(description: "Last day of the event (last playing or course day), ISO 8601 YYYY-MM-DD — same as the first day for a single-day event. NOT deadlines or the letter date. Empty string if not mentioned.")
        var endDate: String
        @Guide(description: "Maximum number of participating teams, only if explicitly stated in the text, otherwise 0.")
        var maxTeams: Int
    }

    private static func appleIntelligenceDraft(fromText text: String) async -> TournamentDraft? {
        guard SystemLanguageModel.default.availability == .available else { return nil }
        let session = LanguageModelSession(instructions: """
            Extrahiere die Angaben zu einer Veranstaltung aus dieser Einladung oder Ausschreibung \
            eines Blindensport-Vereins. Es kann ein Turnier sein, aber auch ein Kurs, ein Lager oder \
            eine andere Veranstaltung. Antworte nur mit den angeforderten Feldern. Erfinde keine \
            Angaben, die im Text nicht vorkommen — lasse ein Feld leer (bzw. bei maxTeams 0), wenn \
            es unklar ist. Den Titel übernimm wörtlich aus dem Text. Einladungen enthalten oft mehrere \
            Daten: Datum des Schreibens, Anmeldeschluss, Meldeschluss, Zahlungsfrist, Anreise. \
            startDate ist der Anreisetag oder Beginn, endDate der letzte Tag der Veranstaltung.
            """)
        do {
            let response = try await session.respond(to: text, generating: InvitationExtraction.self)
            let content = response.content
            var draft = TournamentDraft()
            // The model makes up titles and sports ("Blindensport-Turnier"
            // for a Langlaufkurs): both are checked against the text.
            draft.title = InvitationFieldHints.checkedTitle(content.title, text: text)
            if let sport = InvitationFieldHints.checkedSport(content.sport, title: draft.title, text: text) {
                draft.sport = sport
                draft.sportFound = true
            }
            draft.location = content.location.isEmpty ? (InvitationFieldHints.location(in: text) ?? "") : content.location
            if let venue = InvitationFieldHints.venueAddress(in: text) {
                // A labelled venue/lodging line beats the model, which mixes
                // up lodging names, postcodes and the registration address.
                draft.street = venue.street
                draft.zip = venue.zip
                draft.city = venue.city
            } else {
                draft.street = InvitationFieldHints.cleanedStreet(content.street, zip: content.zip)
                draft.zip = content.zip
                draft.city = content.city
            }
            if !content.country.isEmpty { draft.country = content.country }

            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            let start = formatter.date(from: content.startDate)
            let end = formatter.date(from: content.endDate)
            // Cross-check the model's dates against the text: if it picked a
            // deadline, the letter date, a past date or a date that isn't in
            // the text at all, use the rule-based choice instead.
            if let dates = checkedEventDates(aiStart: start, aiEnd: end, text: text) {
                draft.startDate = dates.start
                draft.endDate = dates.end
            } else {
                draft.datesFound = false
            }
            if content.maxTeams > 0 { draft.maxTeams = content.maxTeams }
            draft.notes = InvitationFieldHints.notes(in: text)
            return draft
        } catch {
            return nil
        }
    }

    // MARK: Deterministic fallback

    static func heuristicDraft(fromText text: String) -> TournamentDraft {
        var draft = TournamentDraft()

        draft.title = InvitationFieldHints.title(in: text)
        if let sport = InvitationFieldHints.sport(title: draft.title, text: text) {
            draft.sport = sport
            draft.sportFound = true
        }
        draft.location = InvitationFieldHints.location(in: text) ?? ""
        draft.notes = InvitationFieldHints.notes(in: text)

        // Tournament dates: scored by context, not simply earliest/latest —
        // invitations also carry deadlines, the letter date and arrival dates.
        if let dates = InvitationDateSelector.eventDates(in: text) {
            draft.startDate = dates.start
            draft.endDate = dates.end
        } else {
            draft.datesFound = false
        }

        // Venue address: a labelled venue/lodging line first, else
        // NSDataDetector over the text without the registration address.
        if let venue = InvitationFieldHints.venueAddress(in: text) {
            draft.street = venue.street
            draft.zip = venue.zip
            draft.city = venue.city
        } else if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) {
            let venueText = InvitationFieldHints.withoutRegistrationAddresses(text)
            let range = NSRange(venueText.startIndex..., in: venueText)
            detector.enumerateMatches(in: venueText, range: range) { match, _, _ in
                guard let match else { return }
                if let components = match.addressComponents {
                    if let street = components[.street], draft.street.isEmpty {
                        draft.street = InvitationFieldHints.cleanedStreet(street, zip: components[.zip] ?? "")
                    }
                    if let city = components[.city], draft.city.isEmpty { draft.city = city }
                    if let zip = components[.zip], draft.zip.isEmpty { draft.zip = zip }
                    if let country = components[.country], draft.country.isEmpty { draft.country = country }
                }
            }
        }

        if let regex = try? NSRegularExpression(pattern: "(\\d{1,3})\\s*(Teams|Mannschaften|Vereinen|Vereine)", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let numberRange = Range(match.range(at: 1), in: text),
           let number = Int(text[numberRange]) {
            draft.maxTeams = number
        }

        return draft
    }

    /// The AI's dates if they hold up against the text, otherwise the
    /// rule-based `InvitationDateSelector` choice (nil if neither has one).
    static func checkedEventDates(aiStart: Date?, aiEnd: Date?, text: String,
                                  now: Date = .now, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        let ruleBased = InvitationDateSelector.eventDates(in: text, now: now, calendar: calendar)
        guard let aiStart else { return ruleBased }
        let start = calendar.startOfDay(for: aiStart)
        let end = max(start, calendar.startOfDay(for: aiEnd ?? aiStart))
        let candidates = InvitationDateSelector.candidates(in: text, now: now, calendar: calendar)
        let match = candidates.first { start >= $0.start && start <= $0.end }
        guard let match, !match.isRejected else { return ruleBased ?? (start, end) }
        // Model gave the first playing day but the text names an arrival day.
        let arrival = InvitationDateSelector.arrivalDate(in: text, before: start, now: now, calendar: calendar)
        return (arrival ?? start, end)
    }
}
