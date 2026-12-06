import Foundation

/// Decides from an invitation's text whether it is for a tournament or for
/// another kind of event, and which of the club's event types fits best
/// (user request 2026-12-04: a shared document must not always become a
/// tournament). Only a starting point: the form opened afterwards lets the
/// user pick another type, and switching to a type of the other kind
/// switches between the tournament and the event form.
///
/// Order:
/// 1. one of the club's type names in the title (longest name first, so
///    "Langlaufkurs" beats "Kurs"),
/// 2. a tournament word in the title ("Turnier", "Cup", "Meisterschaft" …),
/// 3. in the whole text, whichever is mentioned more often: tournament
///    words or the most-mentioned type name (a tie goes to the type name),
/// 4. otherwise a plain event with no type chosen yet.
/// Training types are never suggested: invitations are for tournaments and
/// events. Without any tournament type in `types` (the Events tab's import)
/// tournament words are ignored, so the type name in the text still counts.
nonisolated enum InvitationEventTypeDetector {
    struct Result: Equatable, Sendable {
        /// The type name to preselect; empty when nothing matched.
        var typeName: String
        var behavior: EventType.Behavior
    }

    /// Tournament words that only count at the start of a word, so "Liga"
    /// isn't found in "obligatorisch" ("Ligaspiel", "Cupsieger" still count).
    static let tournamentWordStarts = ["cup", "liga", "spieltag", "championship", "tournament"]
    /// Tournament words that also count at the end of a compound
    /// ("Torballturnier", "Vereinsmeisterschaft").
    static let tournamentWordParts = ["turnier", "meisterschaft"]

    static func detect(title: String, text: String,
                       types: [(name: String, behavior: EventType.Behavior)]) -> Result {
        let candidates = types
            .filter { $0.behavior != .training && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.name.count > $1.name.count }
        let tournament = tournamentResult(types: types)

        if let match = candidates.first(where: { count(of: $0.name, in: title) > 0 })
            ?? candidates.first(where: { endsCompound($0.name, in: title) }) {
            return Result(typeName: match.name, behavior: match.behavior)
        }
        if let tournament, tournamentWordCount(in: title) > 0 { return tournament }

        // Longest name first, so a tie keeps the more specific type.
        var best: (result: Result, count: Int)?
        for candidate in candidates {
            let found = count(of: candidate.name, in: text)
            if found > (best?.count ?? 0) {
                best = (Result(typeName: candidate.name, behavior: candidate.behavior), found)
            }
        }
        if let tournament, tournamentWordCount(in: text) > (best?.count ?? 0) { return tournament }
        if let best { return best.result }
        return Result(typeName: "", behavior: .event)
    }

    /// The club's default tournament type ("Turnier"), or its first one;
    /// nil when tournaments aren't offered at all.
    private static func tournamentResult(types: [(name: String, behavior: EventType.Behavior)]) -> Result? {
        let names = types.filter { $0.behavior == .tournament }.map(\.name)
        guard let first = names.first else { return nil }
        let name = EventType.Behavior.tournament.defaultTypeName.flatMap { names.contains($0) ? $0 : nil } ?? first
        return Result(typeName: name, behavior: .tournament)
    }

    /// A longer type name at the end of a compound word in the title
    /// ("Schilanglaufkurs" → "Langlaufkurs"). Short names don't count, so
    /// "Kurs" doesn't match "Diskurs".
    static func endsCompound(_ name: String, in title: String) -> Bool {
        guard name.count >= 8 else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: fold(name))
        return matches("\\p{L}" + escaped + "(?!\\p{L})", in: title) > 0
    }

    static func tournamentWordCount(in text: String) -> Int {
        tournamentWordStarts.reduce(0) { $0 + matches("(?<!\\p{L})" + NSRegularExpression.escapedPattern(for: $1), in: text) }
            + tournamentWordParts.reduce(0) { $0 + matches(NSRegularExpression.escapedPattern(for: $1), in: text) }
    }

    /// How often the name appears as a whole word or phrase (no letter right
    /// before or after), ignoring case and accents, so "Kurs" doesn't match
    /// "Diskurs".
    static func count(of word: String, in text: String) -> Int {
        let escaped = NSRegularExpression.escapedPattern(for: fold(word))
        return matches("(?<!\\p{L})" + escaped + "(?!\\p{L})", in: text)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive], locale: nil)
    }

    private static func matches(_ pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return 0 }
        let folded = fold(text)
        return regex.numberOfMatches(in: folded, range: NSRange(folded.startIndex..., in: folded))
    }
}
