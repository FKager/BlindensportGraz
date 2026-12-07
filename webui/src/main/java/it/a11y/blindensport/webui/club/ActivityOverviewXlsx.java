package it.a11y.blindensport.webui.club;

import it.a11y.blindensport.webui.xlsx.XlsxPatch;

import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.util.LinkedHashMap;
import java.util.List;

import static it.a11y.blindensport.webui.members.Dates.CLUB_ZONE;

/**
 * Verein › "Aktivitäten" as an Excel file, the same as the app's
 * ActivityOverviewExporter: one sheet, a title row ("Aktivitäten 2026"), a bold
 * header row (frozen with the title) with filter
 * and one row per event or tournament — Datum, Bis (multi-day only), Name,
 * Art, Ort, Teilnehmer (one per line), Kosten, Notiz. Written from scratch (no template).
 */
public final class ActivityOverviewXlsx {
    public static final List<String> HEADERS = List.of("Datum", "Bis", "Name", "Art", "Ort", "Teilnehmer", "Kosten", "Notiz");

    private ActivityOverviewXlsx() {
    }

    public static String fileName(int year) {
        return "Vereinsaktivitäten " + year + ".xlsx";
    }

    public static byte[] of(int year, List<ActivityOverview.Row> rows) {
        String sheetName = "Aktivitäten " + year;
        LinkedHashMap<String, byte[]> parts = new LinkedHashMap<>();
        parts.put("[Content_Types].xml", bytes(CONTENT_TYPES));
        parts.put("_rels/.rels", bytes(ROOT_RELS));
        parts.put("xl/workbook.xml", bytes(workbook(sheetName, rows.size() + 2)));
        parts.put("xl/_rels/workbook.xml.rels", bytes(WORKBOOK_RELS));
        parts.put("xl/styles.xml", bytes(STYLES));
        parts.put("xl/worksheets/sheet1.xml", bytes(sheet(sheetName, rows)));
        return XlsxPatch.zip(parts);
    }

    /**
     * Style ids from STYLES: 1 header, 2 date, 3 wrapped text, 4 euro, 5 title.
     * Row 1 is the title, row 2 the header, the activities start in row 3.
     */
    static String sheet(String title, List<ActivityOverview.Row> rows) {
        StringBuilder xml = new StringBuilder("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
                + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
                + "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"2\" topLeftCell=\"A3\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
                + "<cols><col min=\"1\" max=\"2\" width=\"12\" customWidth=\"1\"/><col min=\"3\" max=\"3\" width=\"32\" customWidth=\"1\"/>"
                + "<col min=\"4\" max=\"5\" width=\"20\" customWidth=\"1\"/><col min=\"6\" max=\"6\" width=\"40\" customWidth=\"1\"/>"
                + "<col min=\"7\" max=\"7\" width=\"14\" customWidth=\"1\"/><col min=\"8\" max=\"8\" width=\"50\" customWidth=\"1\"/></cols><sheetData>");
        xml.append("<row r=\"1\">").append(text(0, 1, title, 5)).append("</row>");
        xml.append("<row r=\"2\">");
        for (int c = 0; c < HEADERS.size(); c++) {
            xml.append(text(c, 2, HEADERS.get(c), 1));
        }
        xml.append("</row>");
        for (int i = 0; i < rows.size(); i++) {
            ActivityOverview.Row row = rows.get(i);
            int r = i + 3;
            LocalDate start = LocalDate.ofInstant(row.event().startDate(), CLUB_ZONE);
            LocalDate end = LocalDate.ofInstant(row.event().endDate(), CLUB_ZONE);
            xml.append("<row r=\"").append(r).append("\">").append(date(0, r, start));
            if (end.isAfter(start)) {
                xml.append(date(1, r, end));
            }
            xml.append(text(2, r, row.event().title(), 3))
                    .append(text(3, r, row.typeName(), 3))
                    .append(text(4, r, row.place(), 3))
                    .append(text(5, r, row.attendeesLines(), 3))
                    .append(euro(6, r, row.cost()))
                    .append(text(7, r, row.notes(), 3))
                    .append("</row>");
        }
        xml.append("</sheetData><autoFilter ref=\"A2:H").append(rows.size() + 2).append("\"/></worksheet>");
        return xml.toString();
    }

    /** Excel's day number (1900 date system): 1970-01-01 is day 25569. */
    static long excelSerial(LocalDate day) {
        return day.toEpochDay() + 25569;
    }

    private static String ref(int column, int row) {
        return (char) ('A' + column) + Integer.toString(row);
    }

    private static String text(int column, int row, String value, int style) {
        if (value == null || value.isEmpty()) {
            return "";
        }
        return "<c r=\"" + ref(column, row) + "\" s=\"" + style + "\" t=\"inlineStr\"><is><t xml:space=\"preserve\">"
                + XlsxPatch.escape(value) + "</t></is></c>";
    }

    private static String euro(int column, int row, java.math.BigDecimal value) {
        if (value == null) {
            return "";
        }
        return "<c r=\"" + ref(column, row) + "\" s=\"4\"><v>"
                + value.setScale(2, java.math.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString() + "</v></c>";
    }

    private static String date(int column, int row, LocalDate day) {
        return "<c r=\"" + ref(column, row) + "\" s=\"2\"><v>" + excelSerial(day) + "</v></c>";
    }

    private static byte[] bytes(String xml) {
        return xml.getBytes(StandardCharsets.UTF_8);
    }

    /** The hidden filter range matches the sheet's autoFilter (header row 2 and all rows). */
    static String workbook(String sheetName, int lastRow) {
        String name = XlsxPatch.escape(sheetName);
        return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
                + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
                + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
                + "<sheets><sheet name=\"" + name + "\" sheetId=\"1\" r:id=\"rId1\"/></sheets>"
                + "<definedNames><definedName name=\"_xlnm._FilterDatabase\" localSheetId=\"0\" hidden=\"1\">'"
                + name + "'!$A$2:$H$" + lastRow + "</definedName></definedNames></workbook>";
    }

    private static final String CONTENT_TYPES = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            + "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
            + "</Types>";

    private static final String ROOT_RELS = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>"
            + "</Relationships>";

    private static final String WORKBOOK_RELS = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
            + "</Relationships>";

    private static final String STYLES = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
            + "<numFmts count=\"2\"><numFmt numFmtId=\"164\" formatCode=\"dd.mm.yyyy\"/><numFmt numFmtId=\"165\" formatCode=\"#,##0.00 &quot;€&quot;\"/></numFmts>"
            + "<fonts count=\"3\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"14\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
            + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
            + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
            + "<cellXfs count=\"6\">"
            + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
            + "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/>"
            + "<xf numFmtId=\"164\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\" applyAlignment=\"1\"><alignment vertical=\"top\"/></xf>"
            + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyAlignment=\"1\"><alignment vertical=\"top\" wrapText=\"1\"/></xf>"
            + "<xf numFmtId=\"165\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\" applyAlignment=\"1\"><alignment vertical=\"top\"/></xf>"
            + "<xf numFmtId=\"0\" fontId=\"2\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/>"
            + "</cellXfs>"
            + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
            + "</styleSheet>";
}
