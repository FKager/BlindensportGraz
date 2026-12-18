import Foundation
import FoundationModels

/// A person read from a shared Teilnehmerliste.
nonisolated struct ParticipantName: Hashable, Sendable {
    var firstName: String
    var lastName: String

    var fullName: String { "\(firstName) \(lastName)" }

    /// Same person whatever the order: "Anna Auer" and "Auer Anna" give the
    /// same key (lowercased, without accents, words sorted).
    var key: String { ParticipantListImporter.key(firstName + " " + lastName) }

    var swapped: ParticipantName { ParticipantName(firstName: lastName, lastName: firstName) }
}

/// What a shared Teilnehmerliste says: who took part, and what it says
/// about the event (title, days) to suggest which one it belongs to.
nonisolated struct ParticipantList: Sendable {
    var names: [ParticipantName] = []
    /// "Betrifft"/"Veranstaltung" line or the heading; empty if none.
    var title: String = ""
    /// Every day named in the list.
    var dates: [Date] = []
    var fileName: String = ""
    var fileData: Data?
}

/// Reads a Teilnehmerliste shared into the app (user request 2026-12-18):
/// any list (Excel, Word, PDF, text), including the Sport Austria form.
///
/// 1. `looksLikeList` tells a list from an invitation (file name or a
///    "Teilnehmerliste" heading near the top).
/// 2. Names: a list with a name column ("Name", "Familien- und Vorname",
///    "Vorname" + "Nachname") is read from that column; otherwise Apple
///    Intelligence picks the names (each one checked against the text), or,
///    without it, every line that looks like a name.
/// 3. Nothing is saved here: `ParticipantListImportView` shows the names,
///    matched against the roster, and the event it suggests, for review.
nonisolated enum ParticipantListImporter {
    // MARK: - Detection

    static func looksLikeList(text: String, fileName: String) -> Bool {
        let name = fileName.lowercased()
        if name.contains("teilnehmer") || name.contains("anwesenheit")
            || name.hasPrefix("tn-") || name.hasPrefix("tn_") || name.hasPrefix("tn ") {
            return true
        }
        let top = text.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .prefix(15)
        return top.contains { line in
            let squeezed = line.lowercased().filter(\.isLetter)
            return squeezed.contains("teilnehmerliste") || squeezed.contains("teilnehmerinnenliste")
                || squeezed.contains("anwesenheitsliste") || squeezed.contains("listederteilnehmer")
        }
    }

    // MARK: - Reading

    /// The list's names, title and days. `useAppleIntelligence` is off in tests.
    static func list(fromText text: String, fileName: String, fileData: Data?,
                     useAppleIntelligence: Bool = true) async -> ParticipantList {
        var list = ParticipantList(title: title(in: text), dates: dates(in: text),
                                   fileName: fileName, fileData: fileData)
        let read = heuristicNames(in: text)
        if read.fromNameColumn {
            list.names = read.names
        } else if useAppleIntelligence, let names = await appleIntelligenceNames(in: text), !names.isEmpty {
            list.names = names
        } else {
            list.names = read.names
        }
        return list
    }

    /// Names from the list's name column if it has one (`fromNameColumn`),
    /// else from every line that looks like a name.
    static func heuristicNames(in text: String) -> (names: [ParticipantName], fromNameColumn: Bool) {
        let rows = text.components(separatedBy: .newlines).map {
            $0.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        if let header = nameHeader(in: rows) {
            var names: [ParticipantName] = []
            for row in rows.dropFirst(header.row + 1) {
                switch header.columns {
                case .split(let first, let last):
                    guard row.indices.contains(first), row.indices.contains(last),
                          isNameWords(row[first]), isNameWords(row[last]) else { continue }
                    names.append(ParticipantName(firstName: capitalised(row[first]), lastName: capitalised(row[last])))
                case .single(let column, let lastFirst):
                    guard row.indices.contains(column), let name = name(from: row[column], lastFirst: lastFirst) else { continue }
                    names.append(name)
                }
            }
            if !names.isEmpty { return (unique(names), true) }
        }
        var names: [ParticipantName] = []
        for row in rows {
            // The first cell with letters, after a running number.
            guard let cell = row.map(strippingNumbering).first(where: { $0.contains(where: \.isLetter) }),
                  let name = name(from: cell, lastFirst: false, allowsCapitals: false) else { continue }
            names.append(name)
        }
        return (unique(names), false)
    }

    private enum NameColumns {
        case split(first: Int, last: Int)
        /// One column; `lastFirst` when its heading says the family name comes first.
        case single(Int, lastFirst: Bool)
    }

    /// The header row naming the name column(s).
    private static func nameHeader(in rows: [[String]]) -> (row: Int, columns: NameColumns)? {
        for (index, row) in rows.enumerated() {
            let cells = row.map { $0.lowercased() }
            if let first = cells.firstIndex(where: { $0 == "vorname" || $0 == "vorname:" }),
               let last = cells.firstIndex(where: { ["nachname", "familienname", "zuname", "nachname:", "familienname:", "zuname:"].contains($0) }) {
                return (index, .split(first: first, last: last))
            }
            if let column = cells.firstIndex(where: isNameHeading) {
                return (index, .single(column, lastFirst: familyNameFirst(cells[column])))
            }
        }
        return nil
    }

    /// "Name", "Familien- und Vorname", "Name, Vorname", "Teilnehmer:in" …
    /// but not "Name des Vereins: …".
    private static func isNameHeading(_ cell: String) -> Bool {
        guard cell.count <= 30 else { return false }
        let letters = cell.filter(\.isLetter)
        return letters.hasSuffix("name") || (letters.hasPrefix("name") && letters.count <= 16)
            || ["namen", "teilnehmer", "teilnehmerin", "teilnehmerinnen", "person"].contains(letters)
    }

    /// "Familien- und Vorname", "Nachname, Vorname" → true;
    /// "Vor- und Zuname", "Name" → false.
    private static func familyNameFirst(_ heading: String) -> Bool {
        guard let given = heading.range(of: "vor") else { return false }
        let family = ["familien", "nach", "zu"].compactMap { heading.range(of: $0)?.lowerBound }.min()
        return family.map { $0 < given.lowerBound } ?? false
    }

    /// "Auer, Anna" (always family name first), else by `lastFirst`.
    /// `allowsCapitals`: names in capitals ("AUER Anna", as the Sport
    /// Austria form asks for) — only in a name column, where a heading in
    /// capitals can't be mistaken for a name.
    static func name(from cell: String, lastFirst: Bool, allowsCapitals: Bool = true) -> ParticipantName? {
        let parts = cell.split(separator: ",", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, isNameWords(parts[0], allowsCapitals: allowsCapitals),
           isNameWords(parts[1], allowsCapitals: allowsCapitals),
           words(parts[0]).count + words(parts[1]).count <= 4 {
            return ParticipantName(firstName: capitalised(parts[1]), lastName: capitalised(parts[0]))
        }
        guard parts.count == 1, isNameWords(cell, allowsCapitals: allowsCapitals) else { return nil }
        let all = words(capitalised(cell))
        guard (2...4).contains(all.count) else { return nil }
        if lastFirst {
            return ParticipantName(firstName: all.dropFirst().joined(separator: " "), lastName: all[0])
        }
        return ParticipantName(firstName: all.dropLast().joined(separator: " "), lastName: all[all.count - 1])
    }

    /// Words that can be (part of) a person's name: capitalised letters,
    /// hyphens and apostrophes, "von"/"van"/"de" … allowed, no digits, and
    /// none of the words a list's headings and footers use.
    static func isNameWords(_ text: String, allowsCapitals: Bool = true) -> Bool {
        let all = words(text)
        guard !all.isEmpty, text.count <= 60 else { return false }
        let particles: Set<String> = ["von", "van", "de", "der", "den", "di", "da", "zu", "del", "la", "le"]
        for word in all {
            if stopWords.contains(word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":.")) ) { return false }
            if particles.contains(word) { continue }
            guard let first = word.first, first.isUppercase,
                  word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" || $0 == "." }),
                  word.contains(where: { $0.isLowercase }) || word.count <= 3 || word.allSatisfy(\.isUppercase)
            else { return false }
        }
        // Outside a name column, words all in capitals are a heading ("TEILNEHMER LISTE").
        return allowsCapitals || !all.contains { $0.count > 3 && $0.allSatisfy(\.isUppercase) }
    }

    /// "AUER" → "Auer", "MÜLLER-LANG" → "Müller-Lang"; mixed case stays.
    static func capitalised(_ text: String) -> String {
        words(text).map { word in
            guard word.count > 1, word.allSatisfy({ !$0.isLowercase }) else { return word }
            return word.lowercased().split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: "-")
        }.joined(separator: " ")
    }

    private static let stopWords: Set<String> = [
        "name", "vorname", "nachname", "familienname", "zuname", "teilnehmer", "teilnehmerin", "teilnehmerinnen",
        "liste", "teilnehmerliste", "teilnehmerinnenliste", "anwesenheitsliste", "datum", "ort", "wohnort",
        "verein", "verband", "unterschrift", "sportler", "sportlerin", "trainer", "trainerin", "betreuer",
        "betreuerin", "gesamt", "summe", "anzahl", "tage", "zeitraum", "betrifft", "seite", "stand",
        "achtung", "bitte", "datenschutz", "nr", "lfd", "veranstaltung", "turnier", "kurs", "team", "mannschaft",
        "graz", "wien", "linz", "salzburg", "innsbruck", "klagenfurt", "österreich", "steiermark", "und", "oder",
        "the", "total", "telefon", "email", "e-mail", "adresse", "straße", "plz", "geburtsdatum", "funktion", "rolle",
        "bis", "vom", "am", "uhr", "januar", "februar", "märz", "april", "mai", "juni", "juli", "august",
        "september", "oktober", "november", "dezember", "montag", "dienstag", "mittwoch", "donnerstag",
        "freitag", "samstag", "sonntag", "blindensport", "sektion", "gvsc", "vsc"
    ]

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// "12." / "12)" / "12" in front of a name is a running number.
    private static func strippingNumbering(_ cell: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*\d+\s*[.)]?\s*"#) else { return cell }
        let range = NSRange(cell.startIndex..., in: cell)
        return regex.stringByReplacingMatches(in: cell, range: range, withTemplate: "")
    }

    private static func unique(_ names: [ParticipantName]) -> [ParticipantName] {
        var seen = Set<String>()
        return names.filter { seen.insert($0.key).inserted }
    }

    /// Lowercased, without accents, words sorted: the order-free name key.
    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_AT"))
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
            .sorted()
            .joined(separator: " ")
    }

    // MARK: - Title and days

    /// The value after "Betrifft:"/"Veranstaltung:" (same line or next
    /// cell), else empty.
    static func title(in text: String) -> String {
        for line in text.components(separatedBy: .newlines) {
            let cells = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            for (index, cell) in cells.enumerated() {
                let lower = cell.lowercased()
                for label in ["betrifft", "veranstaltung", "bezeichnung"] where lower.hasPrefix(label) {
                    let rest = cell.dropFirst(label.count).trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
                    if !rest.isEmpty { return rest }
                    if let next = cells.dropFirst(index + 1).first(where: { !$0.isEmpty }) { return next }
                }
            }
        }
        return ""
    }

    /// Every "7.3.2026"/"07.03.26" in the text, as a day in Vienna.
    static func dates(in text: String) -> [Date] {
        guard let regex = try? NSRegularExpression(pattern: #"\b(\d{1,2})\.\s?(\d{1,2})\.\s?(\d{4}|\d{2})\b"#) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Vienna") ?? .current
        let range = NSRange(text.startIndex..., in: text)
        var days: [Date] = []
        for match in regex.matches(in: text, range: range) {
            func number(_ group: Int) -> Int? {
                Range(match.range(at: group), in: text).flatMap { Int(text[$0]) }
            }
            guard let day = number(1), let month = number(2), var year = number(3),
                  (1...31).contains(day), (1...12).contains(month) else { continue }
            if year < 100 { year += 2000 }
            if let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
               calendar.component(.day, from: date) == day, !days.contains(date) {
                days.append(date)
            }
        }
        return days
    }

    // MARK: - Apple Intelligence

    @Generable
    fileprivate struct ParticipantExtraction {
        @Guide(description: "Every person listed as a participant, in the order of the list. Not the organiser, the club or a contact person named in a header or footer.")
        var people: [Person]
    }

    @Generable
    fileprivate struct Person {
        @Guide(description: "Given name (Vorname) exactly as written.")
        var firstName: String
        @Guide(description: "Family name (Nachname, Familienname) exactly as written.")
        var lastName: String
    }

    /// Names the model found that also appear in the text; nil without the model.
    private static func appleIntelligenceNames(in text: String) async -> [ParticipantName]? {
        guard SystemLanguageModel.default.availability == .available else { return nil }
        let session = LanguageModelSession(instructions: """
            Lies aus dieser Teilnehmerliste eines Blindensport-Vereins die Namen aller Teilnehmer:innen. \
            Lass Überschriften, Vereine, Orte und Unterschriftsfelder weg. Erfinde keine Namen.
            """)
        do {
            let response = try await session.respond(to: text, generating: ParticipantExtraction.self)
            let folded = key(text.replacingOccurrences(of: ",", with: " "))
            let textWords = Set(folded.split(separator: " ").map(String.init))
            let names = response.content.people.compactMap { person -> ParticipantName? in
                let first = person.firstName.trimmingCharacters(in: .whitespaces)
                let last = person.lastName.trimmingCharacters(in: .whitespaces)
                guard !first.isEmpty, !last.isEmpty else { return nil }
                // Every word of the name must be in the text: no made-up people.
                let nameWords = key(first + " " + last).split(separator: " ").map(String.init)
                guard nameWords.allSatisfy(textWords.contains) else { return nil }
                return ParticipantName(firstName: first, lastName: last)
            }
            return unique(names)
        } catch {
            return nil
        }
    }
}
