package it.a11y.blindensport.webui.club;

import it.a11y.blindensport.webui.club.ClubModels.Attendance;
import it.a11y.blindensport.webui.club.ClubModels.BudgetEntry;
import it.a11y.blindensport.webui.club.ClubModels.ClubEvent;
import it.a11y.blindensport.webui.club.ClubModels.EventMember;
import it.a11y.blindensport.webui.club.ClubModels.Membership;
import it.a11y.blindensport.webui.members.MemberRecord;
import it.a11y.blindensport.webui.members.MemberStore;
import it.a11y.blindensport.webui.prae.PraeCalculator.AccountName;
import it.a11y.blindensport.webui.reports.Places;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

import static it.a11y.blindensport.webui.members.Dates.CLUB_ZONE;

/**
 * Verein › "Aktivitäten": the club's events and tournaments of one year (no
 * trainings), by date, with who took part, the note and the cost. Port of the app's
 * ActivityOverview: tournaments list everyone marked present (as on the
 * Teilnehmerliste), plain events the people picked for them plus anyone
 * marked present; each person once, by last name.
 */
public final class ActivityOverview {
    /**
     * {@code typeName} is never empty ("Veranstaltung" for a plain event without a type).
     * {@code cost}: PRAE entered at Anwesenheit plus the budget's "Veranstaltungskosten"
     * linked to the event (as in the Vereinsbudget); null when neither exists.
     */
    public record Row(ClubEvent event, String typeName, List<String> athletes, List<String> staff, String notes,
                      BigDecimal cost) {
        /** Sportler:innen first, then the rest. */
        public List<String> attendees() {
            List<String> all = new ArrayList<>(athletes);
            all.addAll(staff);
            return all;
        }

        /** "Anna Auer, Max Berger – Betreuer:innen: Uli Dorn" (web UI). */
        public String attendeesText() {
            return ActivityOverview.attendeesText(athletes, staff);
        }

        /** Excel: one name per line, the rest after a "Betreuer:innen:" line. */
        public String attendeesLines() {
            return ActivityOverview.attendeesLines(athletes, staff);
        }

        /** "Ort" in Excel: the city (a foreign country appended, as in the other reports), else the venue name. */
        public String place() {
            String city = Places.withForeignCountry(event.city(), event.country()).strip();
            return city.isEmpty() ? Objects.toString(event.location(), "").strip() : city;
        }
    }

    /** Sportler:innen (role "player", or picked directly) and everyone else, each by last name. */
    record People(List<String> athletes, List<String> staff) {
    }

    private record Person(String lastName, String firstName, String name, boolean athlete) {
    }

    static String attendeesLines(List<String> athletes, List<String> staff) {
        if (staff.isEmpty()) {
            return String.join("\n", athletes);
        }
        List<String> lines = new ArrayList<>(athletes);
        lines.add("Betreuer:innen:");
        lines.addAll(staff);
        return String.join("\n", lines);
    }

    static String attendeesText(List<String> athletes, List<String> staff) {
        String players = String.join(", ", athletes);
        if (staff.isEmpty()) {
            return players;
        }
        String rest = "Betreuer:innen: " + String.join(", ", staff);
        return players.isEmpty() ? rest : players + " – " + rest;
    }

    private ActivityOverview() {
    }

    /** Reads what the year needs as the signed-in user (RLS applies) and builds the rows. */
    public static List<Row> load(int year, ClubStore club, MemberStore roster) {
        List<ClubEvent> events = eventsOf(year, club.events());
        if (events.isEmpty()) {
            return List.of();
        }
        List<String> ids = events.stream().map(ClubEvent::id).toList();
        List<String> plainIds = events.stream().filter(e -> "event".equals(e.kind())).map(ClubEvent::id).toList();
        Map<String, MemberRecord> members = new HashMap<>();
        roster.all(false).forEach(m -> members.put(m.id().toLowerCase(Locale.ROOT), m));
        // Budget entries are readable with budget.manage only (RLS): without it the cost is PRAE only.
        return rows(year, events, club.attendances(ids), club.memberships(),
                plainIds.isEmpty() ? List.of() : club.eventMembers(plainIds), members, club.accounts(), club.budget());
    }

    /** Events and tournaments starting in {@code year}. */
    public static List<ClubEvent> eventsOf(int year, List<ClubEvent> events) {
        return events.stream()
                .filter(e -> "event".equals(e.kind()) || "tournament".equals(e.kind()))
                .filter(e -> e.startDate().atZone(CLUB_ZONE).getYear() == year)
                .toList();
    }

    public static List<Row> rows(int year, List<ClubEvent> events, List<Attendance> attendances,
                                 List<Membership> memberships, List<EventMember> eventMembers,
                                 Map<String, MemberRecord> members, Map<String, AccountName> accounts,
                                 List<BudgetEntry> budget) {
        Map<String, Membership> membershipsById = new HashMap<>();
        memberships.forEach(m -> membershipsById.put(m.id(), m));
        return eventsOf(year, events).stream()
                .map(e -> {
                    People people = attendees(e, attendances, membershipsById, eventMembers, members, accounts);
                    return new Row(e, e.typeName().isBlank() ? "Veranstaltung" : e.typeName(),
                            people.athletes(), people.staff(),
                            e.notes() == null ? "" : e.notes().strip(), cost(e, attendances, budget));
                })
                .sorted(Comparator.comparing((Row r) -> r.event().startDate()).thenComparing(r -> r.event().title()))
                .toList();
    }

    /** PRAE amounts of the event's attendances plus its "eventCost" budget entries; null if there are none. */
    static BigDecimal cost(ClubEvent event, List<Attendance> attendances, List<BudgetEntry> budget) {
        List<BigDecimal> amounts = new ArrayList<>();
        attendances.stream().filter(a -> event.id().equals(a.eventId()) && a.attended() && a.praeAmount() != null)
                .forEach(a -> amounts.add(a.praeAmount()));
        budget.stream().filter(b -> "eventCost".equals(b.category()) && event.id().equals(b.eventId()))
                .forEach(b -> amounts.add(b.amount().abs()));
        return amounts.isEmpty() ? null : amounts.stream().reduce(BigDecimal.ZERO, BigDecimal::add);
    }

    /**
     * Split like the Teilnehmerliste: role "player" is a Sportler:in, any other
     * role goes to the rest; someone only picked directly (no team role)
     * counts as Sportler:in.
     */
    private static People attendees(ClubEvent event, List<Attendance> attendances,
                                     Map<String, Membership> memberships, List<EventMember> eventMembers,
                                     Map<String, MemberRecord> members, Map<String, AccountName> accounts) {
        Set<String> seen = new HashSet<>();
        List<Person> people = new ArrayList<>();
        // Present first, so their team role decides. First attendance row by
        // id decides, like the Teilnehmerliste.
        List<Attendance> present = attendances.stream()
                .filter(a -> a.attended() && event.id().equals(a.eventId()))
                .sorted(Comparator.comparing(Attendance::id)).toList();
        for (Attendance a : present) {
            Membership m = memberships.get(a.membershipId());
            if (m != null && seen.add(key(m.userId(), m.memberId(), m.id()))) {
                people.add(person(m.userId(), m.memberId(), members, accounts, "player".equals(m.role())));
            }
        }
        if ("event".equals(event.kind())) {
            for (EventMember d : eventMembers) {
                if (event.id().equals(d.eventId()) && seen.add(key(d.userId(), d.memberId(), d.id()))) {
                    people.add(person(d.userId(), d.memberId(), members, accounts, true));
                }
            }
        }
        List<Person> sorted = people.stream()
                .sorted(Comparator.comparing(Person::lastName).thenComparing(Person::firstName)
                        .thenComparing(Person::name))
                .toList();
        return new People(sorted.stream().filter(Person::athlete).map(Person::name).toList(),
                sorted.stream().filter(p -> !p.athlete()).map(Person::name).toList());
    }

    private static String key(String userId, String memberId, String id) {
        return userId != null ? userId : memberId != null ? memberId : id;
    }

    private static Person person(String userId, String memberId, Map<String, MemberRecord> members,
                                 Map<String, AccountName> accounts, boolean athlete) {
        if (userId != null && accounts.containsKey(userId)) {
            AccountName a = accounts.get(userId);
            String first = Objects.toString(a.firstName(), "");
            String last = Objects.toString(a.lastName(), "");
            String name = (first + " " + last).trim();
            return new Person(last, first, name.isEmpty() ? "?" : name, athlete);
        }
        MemberRecord m = memberId == null ? null : members.get(memberId);
        if (m != null) {
            String first = Objects.toString(m.firstName(), "");
            String last = Objects.toString(m.lastName(), "");
            String name = (first + " " + last).trim();
            return new Person(last, first, name.isEmpty() ? "?" : name, athlete);
        }
        return new Person("", "", "?", athlete);
    }
}
