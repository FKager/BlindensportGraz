import Foundation
import ZIPFoundation

/// The text of an Excel workbook (.xlsx) for the shared-file importers
/// (invitation, Teilnehmerliste): every sheet's rows as lines, the cells of
/// a row separated by tabs at their column positions, so a list keeps its
/// columns ("Nr.<TAB>Name<TAB>Wohnort"). String-level XML reading like the
/// rest of the app's xlsx code; no formulas are evaluated (their last
/// value is used).
nonisolated enum XLSXTextExtractor {
    enum ExtractionError: Error {
        case unreadable
        case tooLarge
    }

    /// `maxBytes` limits the unpacked XML read in all (a small crafted zip
    /// can unpack to gigabytes).
    static func text(fromFileAt url: URL, maxBytes: Int) throws -> String {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
            throw ExtractionError.unreadable
        }
        var budget = maxBytes
        func read(_ path: String) throws -> String? {
            guard let entry = archive[path] else { return nil }
            guard entry.uncompressedSize <= UInt64(budget) else { throw ExtractionError.tooLarge }
            var data = Data()
            _ = try archive.extract(entry) { chunk in
                guard data.count + chunk.count <= budget else { throw ExtractionError.tooLarge }
                data.append(chunk)
            }
            budget -= data.count
            return String(data: data, encoding: .utf8)
        }
        let shared = try read("xl/sharedStrings.xml").map(sharedStrings(fromXML:)) ?? []
        let sheets = archive.map(\.path)
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted { sheetNumber($0) < sheetNumber($1) }
        guard !sheets.isEmpty else { throw ExtractionError.unreadable }
        var lines: [String] = []
        for path in sheets {
            lines += rows(fromSheetXML: try read(path) ?? "", sharedStrings: shared)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// "xl/worksheets/sheet12.xml" → 12, so sheet10 comes after sheet2.
    private static func sheetNumber(_ path: String) -> Int {
        Int(path.dropFirst("xl/worksheets/sheet".count).dropLast(".xml".count)) ?? .max
    }

    /// The shared strings in order; a rich-text entry is its runs joined.
    static func sharedStrings(fromXML xml: String) -> [String] {
        matches(of: #"<si\b[^>]*>(.*?)</si>"#, in: xml).map { texts(in: $0[1]) }
    }

    /// One line per row with any value, cells at their columns, tab-separated.
    static func rows(fromSheetXML xml: String, sharedStrings: [String]) -> [String] {
        var lines: [String] = []
        for row in matches(of: #"<row\b[^>]*>(.*?)</row>"#, in: xml) {
            var cells: [Int: String] = [:]
            for cell in matches(of: #"<c\b([^>]*?)(?:/>|>(.*?)</c>)"#, in: row[1]) {
                let attributes = cell[1]
                let body = cell[2]
                guard let column = attribute("r", in: attributes).flatMap(columnIndex) else { continue }
                let value: String
                switch attribute("t", in: attributes) {
                case "s":
                    guard let index = firstMatch(of: #"<v>(.*?)</v>"#, in: body).flatMap({ Int($0) }),
                          sharedStrings.indices.contains(index) else { continue }
                    value = sharedStrings[index]
                case "inlineStr":
                    value = texts(in: body)
                case "b":
                    continue
                case "str", "e":
                    value = unescape(firstMatch(of: #"<v>(.*?)</v>"#, in: body) ?? "")
                default:
                    value = number(firstMatch(of: #"<v>(.*?)</v>"#, in: body) ?? "")
                }
                let cleaned = value.replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty { cells[column] = cleaned }
            }
            guard let last = cells.keys.max() else { continue }
            lines.append((0...last).map { cells[$0] ?? "" }.joined(separator: "\t"))
        }
        return lines
    }

    /// A whole number in the range of Excel day numbers 2000–2050 is
    /// written as a date ("07.03.2026"): forms like the Teilnehmerliste keep
    /// their dates as day numbers, and the importer looks for dates in the
    /// text. Other numbers stay as written.
    static func number(_ raw: String) -> String {
        guard let value = Double(raw) else { return raw }
        guard value == value.rounded(), (36526...54789).contains(value) else { return raw }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let epoch = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30))!
        guard let date = calendar.date(byAdding: .day, value: Int(value), to: epoch) else { return raw }
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%02d.%02d.%04d", day.day ?? 0, day.month ?? 0, day.year ?? 0)
    }

    /// "AB12" → 27 (zero-based column).
    static func columnIndex(_ reference: String) -> Int? {
        var index = 0
        var sawLetter = false
        for scalar in reference.unicodeScalars {
            guard (65...90).contains(scalar.value) else { break }
            index = index * 26 + Int(scalar.value) - 64
            sawLetter = true
        }
        return sawLetter ? index - 1 : nil
    }

    // MARK: - Minimal XML helpers

    private static func texts(in xml: String) -> String {
        matches(of: #"<t\b[^>]*>(.*?)</t>"#, in: xml).map { unescape($0[1]) }.joined()
    }

    private static func attribute(_ name: String, in attributes: String) -> String? {
        firstMatch(of: #"\b"# + name + #"="([^"]*)""#, in: attributes)
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The capture groups of every match ("" for a group that didn't take part).
    private static func matches(of pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { group in
                Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    private static func firstMatch(of pattern: String, in text: String) -> String? {
        matches(of: pattern, in: text).first.map { $0.count > 1 ? $0[1] : $0[0] }
    }
}
