import Foundation

/// Verein › "Aktivitäten": the club's events and tournaments of one year
/// (no trainings), by date, with who took part, the note and the cost.
enum ActivityOverview {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let startDate: Date
        let endDate: Date
        let title: String
        let typeName: String
        /// Sportler:innen (team role "player", or picked directly), by last name.
        let athletes: [String]
        /// Everyone else (Trainer:in, Assistent:in, other roles), by last name.
        let staff: [String]
        let notes: String
        /// PRAE entered at Anwesenheit plus the budget's "Veranstaltungskosten"
        /// linked to the event (as in the Vereinsbudget); nil when neither exists.
        let cost: Double?
        /// "Ort" in the Excel file: the city (a foreign country appended, as
        /// in the other reports), else the venue name.
        var place: String = ""

        /// Sportler:innen first, then the rest.
        var attendees: [String] { athletes + staff }

        /// "Anna Auer, Max Berger – Betreuer:innen: Uli Dorn" (app).
        var attendeesText: String {
            ActivityOverview.attendeesText(athletes: athletes, staff: staff)
        }

        /// Excel: one name per line, the rest after a "Betreuer:innen:" line.
        var attendeesLines: String {
            ActivityOverview.attendeesLines(athletes: athletes, staff: staff)
        }
    }

    static func attendeesLines(athletes: [String], staff: [String]) -> String {
        guard !staff.isEmpty else { return athletes.joined(separator: "\n") }
        return (athletes + ["Betreuer:innen:"] + staff).joined(separator: "\n")
    }

    /// City with a foreign country appended, else the venue name.
    static func place(of event: SportEvent) -> String {
        let city = event.cityWithCountry.trimmingCharacters(in: .whitespaces)
        return city.isEmpty ? event.location.trimmingCharacters(in: .whitespaces) : city
    }

    static func attendeesText(athletes: [String], staff: [String]) -> String {
        let players = athletes.joined(separator: ", ")
        guard !staff.isEmpty else { return players }
        let rest = "Betreuer:innen: " + staff.joined(separator: ", ")
        return players.isEmpty ? rest : "\(players) – \(rest)"
    }

    /// The club's calendar (Graz): years and days are counted in Vienna time,
    /// as in the web UI and MCP, whatever time zone the phone is in.
    static let clubCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Vienna") ?? .current
        return calendar
    }()

    private static func isListed(_ event: SportEvent) -> Bool {
        event.kind == "event" || event.kind == "tournament"
    }

    /// The years to offer: every year with an event or tournament, and the current one, newest first.
    static func years(events: [SportEvent], now: Date = .now, calendar: Calendar = clubCalendar) -> [Int] {
        var years = Set(events.filter(isListed).map { calendar.component(.year, from: $0.startDate) })
        years.insert(calendar.component(.year, from: now))
        return years.sorted(by: >)
    }

    static func rows(year: Int, events: [SportEvent], budgetEntries: [BudgetEntry] = [],
                     calendar: Calendar = clubCalendar) -> [Row] {
        let shown = events.filter { event in
            isListed(event) && calendar.component(.year, from: event.startDate) == year
        }
        let rows: [Row] = shown.map { event in
            let people = attendees(of: event)
            return Row(id: event.id, startDate: event.startDate, endDate: event.endDate, title: event.title,
                typeName: event.typeName.isEmpty ? "Veranstaltung" : event.typeName,
                athletes: people.athletes, staff: people.staff,
                notes: event.notes.trimmingCharacters(in: .whitespacesAndNewlines),
                cost: cost(of: event, budgetEntries: budgetEntries), place: place(of: event))
        }
        return rows.sorted { ($0.startDate, $0.title) < ($1.startDate, $1.title) }
    }

    /// PRAE amounts of the event's attendances plus its `.eventCost` budget
    /// entries — the split `BudgetSummary.totalEventCost` adds up for the year.
    static func cost(of event: SportEvent, budgetEntries: [BudgetEntry]) -> Double? {
        let prae = event.attendances.filter(\.attended).compactMap(\.praeAmount)
        let logged = budgetEntries.filter { $0.category == .eventCost && $0.event?.id == event.id }.map(\.amount)
        guard !prae.isEmpty || !logged.isEmpty else { return nil }
        return (prae + logged).reduce(0, +)
    }

    /// Tournaments: everyone marked present (as on the Teilnehmerliste).
    /// Club events: the people picked for the event, plus anyone marked
    /// present there. Each person once. Split like the Teilnehmerliste:
    /// role `.player` is a Sportler:in, any other role goes to the rest;
    /// someone only picked directly (no team role) counts as Sportler:in.
    static func attendees(of event: SportEvent) -> (athletes: [String], staff: [String]) {
        var seen = Set<UUID>()
        var people: [(last: String, first: String, name: String, isAthlete: Bool)] = []
        func add(id: UUID, last: String, first: String, name: String, isAthlete: Bool) {
            if seen.insert(id).inserted { people.append((last, first, name, isAthlete)) }
        }
        // Present first, so their team role decides.
        for membership in TeilnehmerlisteExporter.attendedMemberships(of: event) {
            add(id: membership.user?.id ?? membership.member?.id ?? membership.id,
                last: membership.lastName, first: membership.firstName, name: membership.displayName,
                isAthlete: membership.role == .player)
        }
        if event.kind == "event" {
            for direct in event.directMembers {
                add(id: direct.user?.id ?? direct.member?.id ?? direct.id,
                    last: direct.lastName, first: direct.firstName, name: direct.displayName, isAthlete: true)
            }
        }
        let sorted = people.sorted { ($0.last, $0.first, $0.name) < ($1.last, $1.first, $1.name) }
        return (sorted.filter(\.isAthlete).map(\.name), sorted.filter { !$0.isAthlete }.map(\.name))
    }
}
