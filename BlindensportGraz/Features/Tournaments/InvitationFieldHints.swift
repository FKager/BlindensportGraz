import Foundation

/// Rule-based reading of an invitation's labelled lines ("Zeit:", "Ort:",
/// "Meldeschluss:" …) and headings, for tournaments and other events alike
/// (a Langlaufkurs-Ausschreibung came out as "Blindensport-Turnier", user
/// report 2026-12-06). Used by `TournamentInvitationImporter` on its own when
/// Apple Intelligence isn't there, and to check the model's answer when it is.
nonisolated enum InvitationFieldHints {
    // MARK: Title

    /// Header words that are no title on their own ("AUSSCHREIBUNG" above
    /// the real heading).
    private static let headerWords = ["ausschreibung", "einladung", "anmeldung", "information", "infos", "programm"]
    /// Prefixes removed from a heading line.
    private static let titlePrefixes = ["Einladung zum ", "Einladung zur ", "Einladung zu ", "Einladung: ", "Einladung ",
                                        "Ausschreibung zum ", "Ausschreibung zur ", "Ausschreibung für ", "Ausschreibung: ",
                                        "Ausschreibung "]

    /// The event's title: the heading after a lone "Ausschreibung"/"Einladung",
    /// else an "Einladung zum …" line, else the first line naming a
    /// tournament, else the first line that is no label.
    static func title(in text: String) -> String {
        let lines = nonEmptyLines(text)
        for (index, line) in lines.enumerated() where isHeaderWord(line) {
            if let next = lines.dropFirst(index + 1).first(where: { !isHeaderWord($0) && label(of: $0) == nil }) {
                return next
            }
        }
        if let line = lines.first(where: { startsWithPrefix($0) }) {
            return strippingPrefix(line)
        }
        if let line = lines.first(where: { $0.range(of: "turnier", options: .caseInsensitive) != nil && label(of: $0) == nil }) {
            return line
        }
        return lines.first(where: { label(of: $0) == nil }) ?? lines.first ?? ""
    }

    /// The model's title when the document really has it (it tends to make
    /// one up, e.g. "Blindensport-Turnier"), else the rule-based one.
    static func checkedTitle(_ candidate: String, text: String) -> String {
        let cleaned = strippingPrefix(candidate.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"„“”"))))
        if cleaned.count >= 3, fold(text).contains(fold(cleaned)) { return cleaned }
        return title(in: text)
    }

    private static func isHeaderWord(_ line: String) -> Bool {
        let word = fold(line).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return headerWords.contains(word)
    }

    private static func startsWithPrefix(_ line: String) -> Bool {
        titlePrefixes.contains { line.range(of: $0, options: [.caseInsensitive, .anchored]) != nil }
    }

    private static func strippingPrefix(_ line: String) -> String {
        for prefix in titlePrefixes {
            if let range = line.range(of: prefix, options: [.caseInsensitive, .anchored]) {
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }

    // MARK: Sport

    /// Words that name a sport, also inside compounds ("Schilanglaufkurs",
    /// "Torballturnier"); matched at a word's start.
    private static let sportWords: [(word: String, sport: String)] = [
        ("torball", "Torball"), ("goalball", "Goalball"), ("blindenfußball", "Blindenfußball"),
        ("showdown", "Showdown"), ("judo", "Judo"), ("leichtathletik", "Leichtathletik"), ("schwimm", "Schwimmen"),
        // "Schi" only in ski words: plain "schi" would also find "Schiedsrichter".
        ("ski", "Ski"), ("schilanglauf", "Ski"), ("schikurs", "Ski"), ("schifahr", "Ski"), ("schitour", "Ski"),
        ("langlauf", "Ski"), ("radfahr", "Radfahren"), ("tandem", "Radfahren")
    ]

    /// The sport the invitation is about: a sport word in the title wins,
    /// otherwise the one the text mentions most; nil if none.
    static func sport(title: String, text: String) -> String? {
        if let inTitle = mostMentionedSport(in: title) { return inTitle }
        return mostMentionedSport(in: text)
    }

    /// The model's sport if it is one the app knows ("Blindensport" isn't),
    /// else the rule-based one.
    static func checkedSport(_ candidate: String, title: String, text: String) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = Sport.normalize(trimmed)
        if !trimmed.isEmpty, !isOther(normalized) {
            return normalized.rawValue
        }
        if !trimmed.isEmpty, let mapped = mostMentionedSport(in: trimmed) { return mapped }
        return sport(title: title, text: text)
    }

    private static func isOther(_ sport: Sport) -> Bool {
        if case .other = sport { return true }
        return false
    }

    private static func mostMentionedSport(in text: String) -> String? {
        let folded = fold(text)
        var counts: [String: Int] = [:]
        for entry in sportWords {
            let pattern = "(?<!\\p{L})" + NSRegularExpression.escapedPattern(for: fold(entry.word))
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let found = regex.numberOfMatches(in: folded, range: NSRange(folded.startIndex..., in: folded))
            if found > 0 { counts[entry.sport, default: 0] += found }
        }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    // MARK: Venue

    /// "Ort: Ramsau am Dachstein", "Austragungsort: …", "Veranstaltungsort: …".
    static func location(in text: String) -> String? {
        value(of: ["veranstaltungsort", "austragungsort", "spielort", "ort"], in: text)
    }

    /// A street that came with the postcode in front ("A-8972 Ramsau Nr. 31")
    /// keeps only the street part.
    static func cleanedStreet(_ street: String, zip: String) -> String {
        var result = street.trimmingCharacters(in: .whitespaces)
        if !zip.isEmpty, let regex = try? NSRegularExpression(
            pattern: "^(?:[A-Z]{1,2}\\s*-\\s*)?" + NSRegularExpression.escapedPattern(for: zip) + "\\s+") {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        return result
    }

    /// Labels whose line holds the venue's or lodging's address.
    private static let venueLabels = ["adresse", "austragungsort", "veranstaltungsort", "spielort", "halle", "sporthalle",
                                      "quartier", "unterkunft", "ort"]

    /// The address from a venue or lodging line ("Quartier: Hollererhof,
    /// A-8972 Ramsau Nr. 31; Tel. …"): the part with the postcode gives
    /// postcode and city, or the street when it has a house number (rural
    /// addresses: then the city is the "Ort:" place). Never the address
    /// registrations go to.
    static func venueAddress(in text: String) -> (street: String, zip: String, city: String)? {
        let place = location(in: text)
        for line in nonEmptyLines(text) {
            guard let label = label(of: line), venueLabels.contains(label),
                  let colon = line.firstIndex(of: ":") else { continue }
            let value = String(line[line.index(after: colon)...])
            let firstPart = value.components(separatedBy: ";")[0]
            let segments = firstPart.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let regex = try? NSRegularExpression(pattern: "^(?:[A-Z]{1,2}\\s*-\\s*)?(\\d{4,5})\\s+(.+)$") else { return nil }
            for (index, segment) in segments.enumerated() {
                guard let match = regex.firstMatch(in: segment, range: NSRange(segment.startIndex..., in: segment)),
                      let zipRange = Range(match.range(at: 1), in: segment),
                      let restRange = Range(match.range(at: 2), in: segment) else { continue }
                let zip = String(segment[zipRange])
                let rest = String(segment[restRange])
                if rest.rangeOfCharacter(from: .decimalDigits) != nil {
                    // "8972 Ramsau Nr. 31": place and house number.
                    let city = place ?? rest.components(separatedBy: " ").first ?? ""
                    return (rest, zip, city)
                }
                let street = segments[..<index].last { $0.rangeOfCharacter(from: .decimalDigits) != nil } ?? ""
                return (street, zip, rest)
            }
        }
        return nil
    }

    /// Whether a line belongs to where registrations go ("Meldungen an: …",
    /// or the line after one ending in "an:"), so its address isn't the venue.
    static func isRegistrationAddress(_ line: String, previous: String?) -> Bool {
        let folded = fold(line)
        if let label = label(of: line), label.hasSuffix(" an") || label == "kontakt" { return true }
        if folded.contains("tel") || folded.contains("e-mail") || folded.contains("@") { return true }
        if let previous, fold(previous).trimmingCharacters(in: .whitespaces).hasSuffix("an:") { return true }
        return false
    }

    /// The text without the lines naming where registrations go.
    static func withoutRegistrationAddresses(_ text: String) -> String {
        let lines = nonEmptyLines(text)
        return lines.enumerated()
            .filter { !isRegistrationAddress($0.element, previous: $0.offset > 0 ? lines[$0.offset - 1] : nil) }
            .map(\.element)
            .joined(separator: "\n")
    }

    // MARK: Notes

    /// Labelled lines worth keeping with the event, in the document's order.
    private static let noteLabels = [
        "veranstalter", "ausrichter", "sportlicher leiter", "kursleitung", "kursleiter", "leitung", "quartier",
        "unterkunft", "kursbeginn", "kursende", "anreise", "abreise", "meldeschluss", "anmeldeschluss", "nennschluss",
        "kursbeitrag", "startgeld", "nenngeld", "teilnahmegebühr", "vollpensionspreis", "kosten", "preis",
        "meldungen an", "anmeldung an", "anmeldungen an", "kontakt"
    ]

    /// The invitation's key facts as notes: organiser, leaders, lodging,
    /// deadlines, fees and where to register; the line after "Meldungen an"
    /// too when it carries the phone or e-mail.
    static func notes(in text: String) -> String {
        let lines = nonEmptyLines(text)
        var seen = Set<String>()
        var picked: [String] = []
        for (index, line) in lines.enumerated() {
            guard let label = label(of: line), noteLabels.contains(where: { fold($0) == label }),
                  !seen.contains(label) else { continue }
            seen.insert(label)
            picked.append(collapsed(line))
            if label.hasSuffix(" an"), index + 1 < lines.count,
               lines[index + 1].range(of: "tel|e-?mail|@", options: [.regularExpression, .caseInsensitive]) != nil {
                picked.append(collapsed(lines[index + 1]))
            }
        }
        return picked.joined(separator: "\n")
    }

    // MARK: Helpers

    /// The folded label before the first ":" when the line looks like
    /// "Label: value" (label up to four words, no digits).
    static func label(of line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let label = fold(String(line[..<colon])).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label.count <= 30, label.split(separator: " ").count <= 4,
              label.rangeOfCharacter(from: .decimalDigits) == nil else { return nil }
        return label
    }

    private static func value(of labels: [String], in text: String) -> String? {
        for line in nonEmptyLines(text) {
            guard let label = label(of: line), labels.contains(label),
                  let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return collapsed(value) }
        }
        return nil
    }

    private static func nonEmptyLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func collapsed(_ line: String) -> String {
        line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
    }
}
