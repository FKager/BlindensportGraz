import Foundation
import ZIPFoundation

/// Verein › "Aktivitäten" as an Excel file: one sheet, a title row
/// ("Aktivitäten 2026"), a header row (bold, frozen with the title, with filter) and one row per event or tournament —
/// Datum, Bis (multi-day only), Name, Art, Ort, Teilnehmer (one per line), Kosten, Notiz. Written from
/// scratch (no template): an .xlsx is a zip of a few XML parts.
enum ActivityOverviewExporter {
    static let headers = ["Datum", "Bis", "Name", "Art", "Ort", "Teilnehmer", "Kosten", "Notiz"]

    static func export(year: Int, rows: [ActivityOverview.Row],
                       calendar: Calendar = ActivityOverview.clubCalendar) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Vereinsaktivitäten \(year).xlsx")
        let archive = try Archive(url: url, accessMode: .create)
        let parts: [(String, String)] = [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", rootRels),
            ("xl/workbook.xml", workbook(sheetName: "Aktivitäten \(year)", lastRow: rows.count + 2)),
            ("xl/_rels/workbook.xml.rels", workbookRels),
            ("xl/styles.xml", styles),
            ("xl/worksheets/sheet1.xml", sheet(title: "Aktivitäten \(year)", rows: rows, calendar: calendar)),
        ]
        for (path, xml) in parts {
            let data = Data(xml.utf8)
            // Stored, like the other exports (see TeilnehmerlisteExporter).
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                                 compressionMethod: .none) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        return url
    }

    // MARK: - Sheet

    /// Style ids from `styles`: 1 header, 2 date, 3 wrapped text, 4 euro, 5 title.
    /// Row 1 is the title, row 2 the header, the activities start in row 3.
    static func sheet(title: String, rows: [ActivityOverview.Row], calendar: Calendar) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <sheetViews><sheetView workbookViewId="0"><pane ySplit="2" topLeftCell="A3" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>\
        <cols><col min="1" max="2" width="12" customWidth="1"/><col min="3" max="3" width="32" customWidth="1"/>\
        <col min="4" max="5" width="20" customWidth="1"/><col min="6" max="6" width="40" customWidth="1"/>\
        <col min="7" max="7" width="14" customWidth="1"/><col min="8" max="8" width="50" customWidth="1"/></cols><sheetData>
        """
        xml += "<row r=\"1\">" + text(column: 0, row: 1, title, style: 5) + "</row>"
        xml += "<row r=\"2\">" + headers.enumerated().map { text(column: $0.offset, row: 2, $0.element, style: 1) }.joined() + "</row>"
        for (index, row) in rows.enumerated() {
            let r = index + 3
            var cells = date(column: 0, row: r, row.startDate, calendar: calendar)
            if !calendar.isDate(row.endDate, inSameDayAs: row.startDate), row.endDate > row.startDate {
                cells += date(column: 1, row: r, row.endDate, calendar: calendar)
            }
            cells += text(column: 2, row: r, row.title, style: 3)
            cells += text(column: 3, row: r, row.typeName, style: 3)
            cells += text(column: 4, row: r, row.place, style: 3)
            cells += text(column: 5, row: r, row.attendeesLines, style: 3)
            if let cost = row.cost {
                cells += euro(column: 6, row: r, cost)
            }
            cells += text(column: 7, row: r, row.notes, style: 3)
            xml += "<row r=\"\(r)\">\(cells)</row>"
        }
        xml += "</sheetData><autoFilter ref=\"A2:H\(rows.count + 2)\"/></worksheet>"
        return xml
    }

    private static func ref(_ column: Int, _ row: Int) -> String {
        "\(Character(UnicodeScalar(UInt8(65 + column))))\(row)"
    }

    private static func text(column: Int, row: Int, _ value: String, style: Int) -> String {
        guard !value.isEmpty else { return "" }
        return "<c r=\"\(ref(column, row))\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(XMLText.escape(value))</t></is></c>"
    }

    private static func euro(column: Int, row: Int, _ value: Double) -> String {
        "<c r=\"\(ref(column, row))\" s=\"4\"><v>\((value * 100).rounded() / 100)</v></c>"
    }

    private static func date(column: Int, row: Int, _ value: Date, calendar: Calendar) -> String {
        "<c r=\"\(ref(column, row))\" s=\"2\"><v>\(excelSerial(value, calendar: calendar))</v></c>"
    }

    /// Excel's day number (1900 date system, day 0 = 30.12.1899) of the
    /// calendar day `date` falls on in `calendar`'s time zone.
    static func excelSerial(_ date: Date, calendar: Calendar) -> Int {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let epoch = utc.date(from: DateComponents(year: 1899, month: 12, day: 30))!
        let start = utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day))!
        return utc.dateComponents([.day], from: epoch, to: start).day!
    }

    // MARK: - Fixed parts

    /// The hidden filter range matches the sheet's autoFilter (header row 2 and all rows).
    static func workbook(sheetName: String, lastRow: Int) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
        <sheets><sheet name="\(XMLText.escape(sheetName))" sheetId="1" r:id="rId1"/></sheets>\
        <definedNames><definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">'\(XMLText.escape(sheetName))'!$A$2:$H$\(lastRow)</definedName></definedNames>\
        </workbook>
        """
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
    <Default Extension="xml" ContentType="application/xml"/>\
    <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
    <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
    <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\
    </Types>
    """

    private static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>\
    </Relationships>
    """

    private static let workbookRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>\
    <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>\
    </Relationships>
    """

    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
    <numFmts count="2"><numFmt numFmtId="164" formatCode="dd.mm.yyyy"/><numFmt numFmtId="165" formatCode="#,##0.00 &quot;€&quot;"/></numFmts>\
    <fonts count="3"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="14"/><name val="Calibri"/></font></fonts>\
    <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\
    <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
    <cellXfs count="6">\
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>\
    <xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>\
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>\
    <xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>\
    <xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/>\
    </cellXfs>\
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>\
    </styleSheet>
    """
}
