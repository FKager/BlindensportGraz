package it.a11y.blindensport.webui.club;

import it.a11y.blindensport.webui.club.ClubModels.Attendance;
import it.a11y.blindensport.webui.club.ClubModels.BudgetEntry;
import it.a11y.blindensport.webui.club.ClubModels.ClubEvent;
import it.a11y.blindensport.webui.club.ClubModels.EventMember;
import it.a11y.blindensport.webui.club.ClubModels.Membership;
import it.a11y.blindensport.webui.members.MemberRecord;
import it.a11y.blindensport.webui.prae.PraeCalculator.AccountName;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.LocalDate;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import javax.xml.parsers.DocumentBuilderFactory;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Same scenarios as the app's ActivityOverviewTests. */
class ActivityOverviewTest {
    private static ClubEvent event(String id, String kind, String title, String start, String end, String notes,
                                   String eventType) {
        return new ClubEvent(id, kind, title, "Torball", "Graz", "", "", "", "", Instant.parse(start),
                Instant.parse(end), notes, "", null, null, null, List.of(), "", eventType);
    }

    private static MemberRecord member(String id, String first, String last) {
        return new MemberRecord(id, first, last, "", "", "", "", "", "", "", null, "", "", "", "", "", true, null);
    }

    @Test
    void listsEventsAndTournamentsOfTheYearByDateButNoTrainings() {
        List<ClubEvent> events = List.of(
                event("party", "event", "Weihnachtsfeier", "2026-12-12T17:00:00Z", "2026-12-12T21:00:00Z", "  Mit Buffet \n", ""),
                event("cup", "tournament", "Torball-Cup", "2026-03-07T08:00:00Z", "2026-03-08T16:00:00Z", "", ""),
                event("training", "training", "Torballtraining", "2026-02-01T17:00:00Z", "2026-02-01T19:00:00Z", "", ""),
                event("old", "tournament", "Alt", "2025-12-31T08:00:00Z", "2025-12-31T16:00:00Z", "", ""));

        List<ActivityOverview.Row> rows = ActivityOverview.rows(2026, events, List.of(), List.of(), List.of(),
                Map.of(), Map.of(), List.of());

        assertEquals(List.of("Torball-Cup", "Weihnachtsfeier"), rows.stream().map(r -> r.event().title()).toList());
        assertEquals("Turnier", rows.get(0).typeName());
        assertEquals("Mit Buffet", rows.get(1).notes(), "note trimmed");
        assertEquals("Torball", rows.get(1).typeName(), "older plain events fall back to the sport, like typeName");
    }

    @Test
    void anEventWithoutTypeOrSportIsAVeranstaltung() {
        ClubEvent party = new ClubEvent("p", "event", "Feier", "", "Graz", "", "", "", "",
                Instant.parse("2026-06-01T10:00:00Z"), Instant.parse("2026-06-01T12:00:00Z"), "", "", null, null, null,
                List.of(), "", "");
        assertEquals("Veranstaltung", ActivityOverview.rows(2026, List.of(party), List.of(), List.of(), List.of(),
                Map.of(), Map.of(), List.of()).get(0).typeName());
    }

    @Test
    void tournamentAttendeesAreThosePresentEventAttendeesThosePicked() {
        ClubEvent cup = event("cup", "tournament", "Cup", "2026-03-07T08:00:00Z", "2026-03-07T16:00:00Z", "", "");
        ClubEvent party = event("party", "event", "Feier", "2026-06-01T10:00:00Z", "2026-06-01T12:00:00Z", "", "");
        Map<String, MemberRecord> members = new HashMap<>();
        members.put("zoe", member("zoe", "Zoe", "Auer"));
        members.put("max", member("max", "Max", "Berger"));
        members.put("ida", member("ida", "Ida", "Cerny"));
        Map<String, AccountName> accounts = Map.of("acc", new AccountName("Uli", "Dorn"));
        List<Membership> memberships = List.of(
                new Membership("m-zoe", "t", "zoe", null, "player", null),
                new Membership("m-max", "t", "max", null, "coach", null),
                new Membership("m-ida", "t", "ida", null, "player", null),
                new Membership("m-acc", "t", null, "acc", "player", null));
        List<Attendance> attendances = List.of(
                new Attendance("a1", "cup", "m-max", true, null),
                new Attendance("a2", "cup", "m-zoe", true, null),
                new Attendance("a3", "cup", "m-ida", false, null),
                new Attendance("a4", "cup", "m-acc", true, null),
                new Attendance("a5", "party", "m-max", true, null)); // same person once
        List<EventMember> picked = List.of(
                new EventMember("e1", "party", "max", null),
                new EventMember("e2", "party", "ida", null),
                new EventMember("e3", "cup", "zoe", null)); // only plain events use picks

        List<ActivityOverview.Row> rows = ActivityOverview.rows(2026, List.of(cup, party), attendances, memberships,
                picked, members, accounts, List.of());

        assertEquals(List.of("Zoe Auer", "Uli Dorn"), rows.get(0).athletes(), "Sportler:innen by last name");
        assertEquals(List.of("Max Berger"), rows.get(0).staff(), "the coach after them");
        assertEquals(List.of("Zoe Auer", "Uli Dorn", "Max Berger"), rows.get(0).attendees());
        assertEquals(List.of("Ida Cerny"), rows.get(1).athletes(), "picked directly, no team role: Sportler:in");
        assertEquals(List.of("Max Berger"), rows.get(1).staff(), "present as coach: the role decides");
    }

    @Test
    void attendeesTextPutsTheRestAfterASeparator() {
        assertEquals("Zoe Zach, Ida Cerny – Betreuer:innen: Max Berger",
                ActivityOverview.attendeesText(List.of("Zoe Zach", "Ida Cerny"), List.of("Max Berger")));
        assertEquals("Zoe Zach", ActivityOverview.attendeesText(List.of("Zoe Zach"), List.of()));
        assertEquals("Betreuer:innen: Max Berger", ActivityOverview.attendeesText(List.of(), List.of("Max Berger")));
        assertEquals("Zoe Zach\nIda Cerny\nBetreuer:innen:\nMax Berger",
                ActivityOverview.attendeesLines(List.of("Zoe Zach", "Ida Cerny"), List.of("Max Berger")));
        assertEquals("Zoe Zach", ActivityOverview.attendeesLines(List.of("Zoe Zach"), List.of()));
        assertEquals("Betreuer:innen:\nMax Berger", ActivityOverview.attendeesLines(List.of(), List.of("Max Berger")));
    }

    @Test
    void costIsPraePlusLoggedEventCostsOfTheEvent() {
        ClubEvent cup = event("cup", "tournament", "Cup", "2026-03-07T08:00:00Z", "2026-03-07T16:00:00Z", "", "");
        ClubEvent party = event("party", "event", "Feier", "2026-06-01T10:00:00Z", "2026-06-01T12:00:00Z", "", "");
        List<Attendance> attendances = List.of(
                new Attendance("a1", "cup", "m", true, new BigDecimal("40")),
                new Attendance("a2", "cup", "n", true, null));
        Instant day = Instant.parse("2026-03-07T08:00:00Z");
        List<BudgetEntry> budget = List.of(
                new BudgetEntry("b1", "eventCost", new BigDecimal("60.50"), day, "Halle", "cup", ""),
                new BudgetEntry("b2", "otherExpense", new BigDecimal("99"), day, "", "cup", ""),
                new BudgetEntry("b3", "donation", new BigDecimal("500"), day, "", "party", ""));

        List<ActivityOverview.Row> rows = ActivityOverview.rows(2026, List.of(cup, party), attendances, List.of(),
                List.of(), Map.of(), Map.of(), budget);

        assertEquals(0, new BigDecimal("100.50").compareTo(rows.get(0).cost()), "PRAE + Veranstaltungskosten only");
        assertEquals(null, rows.get(1).cost(), "income is no cost");
    }

    @Test
    void excelSerialIsTheCalendarDay() {
        assertEquals(46023, ActivityOverviewXlsx.excelSerial(LocalDate.of(2026, 1, 1)));
        assertEquals(46088, ActivityOverviewXlsx.excelSerial(LocalDate.of(2026, 3, 7)));
    }

    @Test
    void thePlaceIsTheCityWithAForeignCountryElseTheVenue() {
        ClubEvent venueOnly = event("a", "event", "A", "2026-03-07T08:00:00Z", "2026-03-07T16:00:00Z", "", "");
        ClubEvent abroad = new ClubEvent("b", "tournament", "B", "Torball", "Halle", "", "", "Prag", "Tschechien",
                Instant.parse("2026-03-07T08:00:00Z"), Instant.parse("2026-03-07T16:00:00Z"), "", "", null, null, null,
                List.of(), "", "");
        ClubEvent home = new ClubEvent("c", "tournament", "C", "Torball", "Halle", "", "", "Linz", "Österreich",
                Instant.parse("2026-03-07T08:00:00Z"), Instant.parse("2026-03-07T16:00:00Z"), "", "", null, null, null,
                List.of(), "", "");
        assertEquals("Graz", new ActivityOverview.Row(venueOnly, "", List.of(), List.of(), "", null).place());
        assertEquals("Prag, Tschechien", new ActivityOverview.Row(abroad, "", List.of(), List.of(), "", null).place());
        assertEquals("Linz", new ActivityOverview.Row(home, "", List.of(), List.of(), "", null).place());
    }

    @Test
    void theWorkbookHasHeaderRowsAndEscapedText() throws Exception {
        ClubEvent cup = event("cup", "tournament", "Cup <A&B>", "2026-03-07T08:00:00Z", "2026-03-08T16:00:00Z", "", "");
        ClubEvent party = event("party", "event", "Feier", "2026-06-01T10:00:00Z", "2026-06-01T20:00:00Z", "Mit Buffet", "");
        List<ActivityOverview.Row> rows = List.of(
                new ActivityOverview.Row(cup, "Turnier", List.of("Zoe Auer", "Ida Cerny"), List.of("Max Berger"), "",
                        new BigDecimal("123.456")),
                new ActivityOverview.Row(party, "Vereinsveranstaltung", List.of(), List.of(), "Mit Buffet", null));

        Map<String, String> parts = unzip(ActivityOverviewXlsx.of(2026, rows));

        assertEquals(java.util.Set.of("[Content_Types].xml", "_rels/.rels", "xl/workbook.xml",
                "xl/_rels/workbook.xml.rels", "xl/styles.xml", "xl/worksheets/sheet1.xml"), parts.keySet());
        for (Map.Entry<String, String> part : parts.entrySet()) {
            DocumentBuilderFactory.newInstance().newDocumentBuilder()
                    .parse(new ByteArrayInputStream(part.getValue().getBytes(StandardCharsets.UTF_8)));
        }
        String sheet = parts.get("xl/worksheets/sheet1.xml");
        assertTrue(sheet.contains("<row r=\"1\"><c r=\"A1\" s=\"5\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Aktivitäten 2026</t>"),
                "title row");
        assertTrue(sheet.contains("<c r=\"A2\" s=\"1\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Datum</t>"), "header in row 2");
        ActivityOverviewXlsx.HEADERS.forEach(h -> assertTrue(sheet.contains(">" + h + "</t>"), h));
        assertTrue(sheet.contains("Cup &lt;A&amp;B&gt;"), sheet);
        assertTrue(sheet.contains("<c r=\"E3\" s=\"3\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Graz</t>"),
                "Ort in its own column");
        assertTrue(sheet.contains(">Zoe Auer\nIda Cerny\nBetreuer:innen:\nMax Berger</t>"), "one member per line");
        assertTrue(sheet.contains("<c r=\"A3\" s=\"2\"><v>46088</v></c><c r=\"B3\" s=\"2\"><v>46089</v></c>"),
                "multi-day tournament gets an end date");
        assertFalse(sheet.contains("r=\"B4\""), "one-day event: no end date");
        assertTrue(sheet.contains("<c r=\"G3\" s=\"4\"><v>123.46</v></c>"), "cost as a euro number");
        assertFalse(sheet.contains("r=\"G4\""), "no cost entered: empty cell");
        assertTrue(sheet.contains("<autoFilter ref=\"A2:H4\"/>"), sheet);
        assertTrue(parts.get("xl/workbook.xml").contains("name=\"Aktivitäten 2026\""));
        assertTrue(parts.get("xl/workbook.xml").contains("'Aktivitäten 2026'!$A$2:$H$4</definedName>"),
                "hidden filter range matches the autoFilter");
        assertEquals("Vereinsaktivitäten 2026.xlsx", ActivityOverviewXlsx.fileName(2026));
        String other = unzip(ActivityOverviewXlsx.of(2024, rows)).get("xl/worksheets/sheet1.xml");
        assertTrue(other.contains(">Aktivitäten 2024</t>"), "title shows the chosen year");
        assertFalse(other.contains("2026</t>"), "no other year in the title");
    }

    private static Map<String, String> unzip(byte[] zip) throws IOException {
        Map<String, String> parts = new HashMap<>();
        try (ZipInputStream in = new ZipInputStream(new ByteArrayInputStream(zip))) {
            for (ZipEntry e = in.getNextEntry(); e != null; e = in.getNextEntry()) {
                parts.put(e.getName(), new String(in.readAllBytes(), StandardCharsets.UTF_8));
            }
        }
        return parts;
    }
}
