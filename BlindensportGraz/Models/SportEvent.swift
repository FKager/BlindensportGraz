import Foundation
import SwiftData

/// Base type for anything that's fundamentally "a sport happening at a place
/// and time": a plain SportEvent, or (via the Training/Tournament subclasses
/// in their own files) a training session or a tournament. `kind` is a
/// stored discriminator ("event"/"training"/"tournament") — SwiftData's
/// polymorphic fetch means a plain `@Query`/`FetchDescriptor<SportEvent>`
/// returns Training/Tournament instances too, so any query that wants ONLY
/// plain events (EventsListView, DashboardView) must filter on
/// `kind == "event"`.
///
/// Training/Tournament subclass this across separate files
/// (`Training.swift`/`Tournament.swift`) — Swift class inheritance doesn't
/// require the same file, only the same module, so splitting Models.swift
/// per-@Model-class (audit.md Architecture Finding 2) didn't need to keep
/// this hierarchy artificially bundled together.
@Model
@available(iOS 26, *)
class SportEvent {
    @Attribute(.unique) var id: UUID = UUID()
    var kind: String = "event" // "event", "training", "tournament"
    var title: String = ""
    var sport: String = ""
    /// Name of an `EventType` (Training, Turnier, Kurs …); empty on rows
    /// synced before event types existed — see `typeName`.
    var eventType: String = ""
    var location: String = "" // venue name, e.g. "Sporthalle Eggenberg" — see street/zip/city/country below for the postal address
    var street: String = ""
    var zip: String = ""
    var city: String = ""
    var country: String = ""
    var startDate: Date = Date.now
    var endDate: Date = Date.now
    var notes: String = ""
    var createdBy: String = ""
    var createdAt: Date = Date.now
    // Empty = visible to everyone; non-empty = scoped to members of any listed team.
    var teams: [Team] = []

    @Relationship(deleteRule: .cascade, inverse: \EventParticipation.event)
    var participations: [EventParticipation] = []

    // Plain-Event-only roster (Training/Tournament keep using `teams` +
    // `rosterAcrossTeams` below) — people picked directly by an admin/coach,
    // not via a Team. See EventMembership.swift's doc comment.
    @Relationship(deleteRule: .cascade, inverse: \EventMembership.event)
    var directMembers: [EventMembership] = []

    @Relationship(deleteRule: .cascade, inverse: \EventImage.event)
    var images: [EventImage] = []

    @Relationship(deleteRule: .cascade, inverse: \Attendance.event)
    var attendances: [Attendance] = []

    init(id: UUID = UUID(),
         title: String,
         sport: String,
         location: String,
         street: String = "",
         zip: String = "",
         city: String = "",
         country: String = "",
         startDate: Date,
         endDate: Date,
         notes: String = "",
         createdBy: String = "",
         createdAt: Date = .now,
         teams: [Team] = []) {
        self.id = id
        self.title = title
        self.sport = sport
        self.location = location
        self.street = street
        self.zip = zip
        self.city = city
        self.country = country
        self.startDate = startDate
        self.endDate = endDate
        self.notes = notes
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.teams = teams
    }
}

nonisolated extension SportEvent {
    /// The club's uniqueness rule for anything on the calendar: an event is
    /// identified by its name + Sportart + Zeitpunkt, so the *same* training,
    /// tournament or plain event can never be entered twice. Returns an
    /// existing event of ANY kind that already matches — `FetchDescriptor<SportEvent>`
    /// is polymorphic, so this one query also covers `Training`/`Tournament`.
    ///
    /// `title` is compared trimmed + case-insensitively. `startDate` is
    /// compared at `granularity` — `.minute` for trainings/plain events (they
    /// have a real Uhrzeit the user picks), `.day` for tournaments (the
    /// tournament UI only ever picks a date, so the stored time is just
    /// whatever `Date.now` was at creation and must be ignored). Pass the
    /// event being edited as `excluding` so it never collides with itself.
    /// Fetch-all-then-filter-in-Swift, matching the calculators' convention
    /// rather than a relationship-path `#Predicate`.
    enum DateGranularity {
        case minute, day

        var components: Set<Calendar.Component> {
            switch self {
            case .minute: return [.year, .month, .day, .hour, .minute]
            case .day: return [.year, .month, .day]
            }
        }
    }

    static func duplicate(title: String,
                          sport: String,
                          startDate: Date,
                          granularity: DateGranularity = .minute,
                          excluding excludedID: UUID? = nil,
                          in context: ModelContext) -> SportEvent? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTitle.isEmpty else { return nil }
        let calendar = Calendar.current
        let fields = granularity.components
        let target = calendar.dateComponents(fields, from: startDate)
        let all = (try? context.fetch(FetchDescriptor<SportEvent>())) ?? []
        return all.first { other in
            other.id != excludedID
                && other.sport == sport
                && other.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTitle
                && calendar.dateComponents(fields, from: other.startDate) == target
        }
    }

    /// Every team-roster entry across all assigned teams, deduped by the
    /// underlying person (someone on two assigned teams appears once) and
    /// sorted by last name. The single source of the Anwesenheit roster —
    /// `TrainingDetailView`/`TournamentDetailView`'s `allMemberships` and
    /// `AttendanceRollCallView` all read this (architecture-review.md §1.2,
    /// which flagged that dedup logic being copy-pasted across those views).
    var rosterAcrossTeams: [TeamMembership] {
        var seen = Set<UUID>()
        var result: [TeamMembership] = []
        for team in teams {
            for membership in team.memberships {
                let key = membership.user?.id ?? membership.member?.id ?? membership.id
                if seen.insert(key).inserted { result.append(membership) }
            }
        }
        return result.sortedByLastName()
    }

    /// Combines street/zip/city/country into one display line, e.g.
    /// "Hauptstraße 12, 8010 Graz, Österreich" — mirrors Member.fullAddress
    /// exactly (same join logic). Not stored, so it can't be used as a
    /// @Query sort key.
    var fullAddress: String {
        let zipCity = [zip, city].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
        return [street, zipCity, country].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: ", ")
    }

    /// `city` with `country` appended, comma-separated, but only when
    /// `country` is set to something other than "Österreich" — Austria is
    /// the assumed default for this club's events, so it stays implicit.
    /// Feeds the KostZ "ORT:" field (H3) and the Teilnehmerliste's "Ort".
    /// Kept separate from `fullAddress` above, which always shows
    /// `country` as part of the full postal address.
    var cityWithCountry: String {
        PlaceFormat.appendingForeignCountry(country, to: city)
    }

    /// Inclusive count of calendar days this event spans — a tournament
    /// running Fri-Sun is 3, not 2. Same day-count convention as
    /// TeilnehmerlisteExport's private `dayCount(from:to:)`/KostZExport's
    /// `dayCount` (kept separate rather than consolidated — out of scope for
    /// the PRAE change that introduced this shared one). Used to size a
    /// tournament's PRAE picker max (`PraeCalculator.dailyCap * dayCount`)
    /// and to spread a tournament's single PRAE amount evenly across its
    /// days (`PraeCalculator.summaries(for:tournament:)`).
    var dayCount: Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
        return max(1, days + 1)
    }

    /// Sum of every PRAE amount entered for this event's attendances, shown
    /// as "Gesamtkosten" in TrainingDetailView/TournamentDetailView's
    /// Anwesenheit section, and as the "cost" column in TournamentRow's
    /// overview list (user request). Factored out of those two views (each
    /// had its own identical private copy) so there's one source of truth —
    /// `praeAmount` is nil, not 0, when unset (see `setPraeAmount`), so this
    /// naturally excludes attendances nobody entered a PRAE amount for.
    var totalPraeAmount: Double {
        attendances.filter(\.attended).compactMap { $0.praeAmount }.reduce(0, +)
    }
}

extension SportEvent {
    /// Plain events created before event types existed kept their type in
    /// `sport` (see `typeName`). Moves it to `eventType` so editing shows it
    /// in the type picker, not as a sport. Does nothing for other events.
    func moveLegacyTypeOutOfSport() {
        guard kind == "event", eventType.isEmpty, !sport.isEmpty else { return }
        eventType = sport
        sport = ""
    }

    /// The event type to show: the stored one, else the default for the
    /// kind ("Training"/"Turnier"), else — for plain events created before
    /// event types existed — the type the old picker wrote into `sport`.
    var typeName: String {
        if !eventType.isEmpty { return eventType }
        if let name = EventType.Behavior(rawValue: kind)?.defaultTypeName { return name }
        return sport
    }
}
