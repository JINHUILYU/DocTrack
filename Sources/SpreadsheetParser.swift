import Foundation
import CoreFoundation

public struct SpreadsheetCell: Equatable, Hashable, Sendable {
    public let value: String
    /// 若单元格带有公式，则以 `=` 开头（例如 `=SUM(B2:B5)`）；普通值单元格为 `nil`。
    public let formula: String?

    public init(value: String = "", formula: String? = nil) {
        self.value = value
        if let f = formula, !f.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = f.trimmingCharacters(in: .whitespacesAndNewlines)
            self.formula = trimmed.hasPrefix("=") ? trimmed : "=\(trimmed)"
        } else {
            self.formula = nil
        }
    }

    public static let empty = SpreadsheetCell(value: "", formula: nil)

    public var isEmpty: Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && formula == nil
    }
}

public struct SpreadsheetSheet: Equatable, Sendable {
    public let name: String
    public let isHidden: Bool
    /// 规整化的二维网格 `rows[rowIndex][colIndex]`
    public let rows: [[SpreadsheetCell]]
    public let mergedRanges: [String]

    public var rowCount: Int { rows.count }
    public var columnCount: Int { rows.first?.count ?? 0 }
}

public struct SpreadsheetWorkbook: Equatable, Sendable {
    public let sheets: [SpreadsheetSheet]

    public static let empty = SpreadsheetWorkbook(sheets: [])
}

/// OOXML Excel (.xlsx / .xlsm) 与 .csv / .tsv 解析器（含共享字符串去注音、日期序列值格式化与共享公式相对引用展开）
public enum SpreadsheetParser {
    private enum CellStyleKind {
        case general
        case date(hasTime: Bool)
        case percent
    }

    private struct SharedFormulaMaster {
        let baseRow: Int
        let baseCol: Int
        let formula: String
    }

    public static func parse(data: Data, fileExtension: String) throws -> SpreadsheetWorkbook {
        if data.isEmpty {
            return .empty
        }
        let ext = fileExtension.lowercased()
        if ext == "csv" || ext == "tsv" {
            return parseCSV(data: data, defaultDelimiter: ext == "tsv" ? "\t" : nil)
        }
        return try parseXLSX(data: data)
    }

    // MARK: - XLSX / XLSM Parser

    public static func parseXLSX(data: Data) throws -> SpreadsheetWorkbook {
        let archive = try ZipArchive(data: data)
        guard let wbData = archive.extractOptionalData(path: "xl/workbook.xml") else {
            throw ZipError.entryNotFound("xl/workbook.xml")
        }

        let sharedStrings = parseSharedStrings(archive: archive)
        let styleKinds = parseCellStyles(archive: archive)
        let wbRels = parseWorkbookRels(archive: archive)

        let wbDoc = try XMLHelpers.parseDocument(data: wbData)
        guard let root = wbDoc.rootElement() else {
            return .empty
        }

        // 检查是否使用 1904 日期系统
        let date1904: Bool = {
            if let wbPr = root.firstChild(named: "workbookPr"),
               let flag = wbPr.attr("date1904")?.lowercased() {
                return flag == "1" || flag == "true"
            }
            return false
        }()

        let sheetsContainer = root.firstChild(named: "sheets") ?? root
        var parsedSheets: [SpreadsheetSheet] = []

        for (idx, sheetElem) in sheetsContainer.children(named: "sheet").enumerated() {
            let name = sheetElem.attr("name") ?? "Sheet\(idx + 1)"
            let state = sheetElem.attr("state")?.lowercased() ?? "visible"
            let isHidden = (state == "hidden" || state == "veryhidden")
            let rId = sheetElem.attr("id") ?? ""

            let sheetPath: String
            if let relTarget = wbRels[rId] {
                if relTarget.hasPrefix("/") {
                    sheetPath = ZipArchive.normalizePath(relTarget)
                } else if relTarget.hasPrefix("xl/") {
                    sheetPath = ZipArchive.normalizePath(relTarget)
                } else {
                    sheetPath = ZipArchive.normalizePath("xl/\(relTarget)")
                }
            } else {
                sheetPath = "xl/worksheets/sheet\(idx + 1).xml"
            }

            guard let sheetXML = archive.extractOptionalData(path: sheetPath) else {
                continue
            }

            let sheet = try parseWorksheet(
                data: sheetXML,
                name: name,
                isHidden: isHidden,
                sharedStrings: sharedStrings,
                styleKinds: styleKinds,
                date1904: date1904
            )
            parsedSheets.append(sheet)
        }

        return SpreadsheetWorkbook(sheets: parsedSheets)
    }

    private static func parseWorksheet(
        data: Data,
        name: String,
        isHidden: Bool,
        sharedStrings: [String],
        styleKinds: [CellStyleKind],
        date1904: Bool
    ) throws -> SpreadsheetSheet {
        let doc = try XMLHelpers.parseDocument(data: data)
        guard let root = doc.rootElement() else {
            return SpreadsheetSheet(name: name, isHidden: isHidden, rows: [], mergedRanges: [])
        }

        var sparseRows: [Int: [Int: SpreadsheetCell]] = [:]
        var maxRowIdx = -1
        var maxColIdx = -1
        var sharedMasters: [String: SharedFormulaMaster] = [:]

        if let sheetData = root.firstChild(named: "sheetData") {
            var nextRowFallback = 0
            for rowElem in sheetData.children(named: "row") {
                let rowIdx: Int
                if let rStr = rowElem.attr("r"), let r1Based = Int(rStr), r1Based >= 1 {
                    rowIdx = r1Based - 1
                } else {
                    rowIdx = nextRowFallback
                }
                nextRowFallback = rowIdx + 1

                var rowCells = sparseRows[rowIdx] ?? [:]
                var nextColFallback = 0

                for cElem in rowElem.children(named: "c") {
                    let coord = cElem.attr("r").flatMap { parseCellReference($0) }
                    let colIdx = coord?.col ?? nextColFallback
                    let effectiveRow = coord?.row ?? rowIdx
                    nextColFallback = colIdx + 1

                    let cell = parseSingleCell(
                        cElem,
                        row: effectiveRow,
                        col: colIdx,
                        sharedStrings: sharedStrings,
                        styleKinds: styleKinds,
                        date1904: date1904,
                        sharedMasters: &sharedMasters
                    )

                    if !cell.isEmpty {
                        if effectiveRow == rowIdx {
                            rowCells[colIdx] = cell
                        } else {
                            var targetRow = sparseRows[effectiveRow] ?? [:]
                            targetRow[colIdx] = cell
                            sparseRows[effectiveRow] = targetRow
                        }
                        if effectiveRow > maxRowIdx { maxRowIdx = effectiveRow }
                        if colIdx > maxColIdx { maxColIdx = colIdx }
                    }
                }

                if !rowCells.isEmpty {
                    sparseRows[rowIdx] = rowCells
                }
            }
        }

        var mergedRanges: [String] = []
        if let mergeContainer = root.firstChild(named: "mergeCells") {
            for mc in mergeContainer.children(named: "mergeCell") {
                if let ref = mc.attr("ref"), !ref.isEmpty {
                    mergedRanges.append(ref)
                }
            }
        }

        guard maxRowIdx >= 0 && maxColIdx >= 0 else {
            return SpreadsheetSheet(name: name, isHidden: isHidden, rows: [], mergedRanges: mergedRanges)
        }

        // 限制极端稀疏空尾（防御整列格式刷导致的百万空行，实际上面仅非空 cell 更新了 maxRowIdx/maxColIdx）
        let rowTotal = min(maxRowIdx + 1, 200_000)
        let colTotal = min(maxColIdx + 1, 2_000)

        var grid = Array(
            repeating: Array(repeating: SpreadsheetCell.empty, count: colTotal),
            count: rowTotal
        )
        for (r, cols) in sparseRows where r >= 0 && r < rowTotal {
            for (c, cell) in cols where c >= 0 && c < colTotal {
                grid[r][c] = cell
            }
        }

        return SpreadsheetSheet(
            name: name,
            isHidden: isHidden,
            rows: grid,
            mergedRanges: mergedRanges
        )
    }

    private static func parseSingleCell(
        _ cElem: XMLElement,
        row: Int,
        col: Int,
        sharedStrings: [String],
        styleKinds: [CellStyleKind],
        date1904: Bool,
        sharedMasters: inout [String: SharedFormulaMaster]
    ) -> SpreadsheetCell {
        let cellType = cElem.attr("t") ?? "n"
        let styleIdx = cElem.attr("s").flatMap { Int($0) }
        let styleKind: CellStyleKind = {
            if let s = styleIdx, s >= 0, s < styleKinds.count {
                return styleKinds[s]
            }
            return .general
        }()

        // 1. 解析公式（包括普通公式与 shared 拖动填充共享公式）
        var resolvedFormula: String?
        if let fElem = cElem.firstChild(named: "f") {
            let fType = fElem.attr("t")?.lowercased()
            let rawFormula = (fElem.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if fType == "shared", let si = fElem.attr("si") {
                if !rawFormula.isEmpty {
                    sharedMasters[si] = SharedFormulaMaster(
                        baseRow: row,
                        baseCol: col,
                        formula: rawFormula
                    )
                    resolvedFormula = rawFormula
                } else if let master = sharedMasters[si] {
                    resolvedFormula = translateSharedFormula(
                        master.formula,
                        dRow: row - master.baseRow,
                        dCol: col - master.baseCol
                    )
                }
            } else if !rawFormula.isEmpty {
                resolvedFormula = rawFormula
            }
        }

        // 2. 解析显示值 / 缓存计算值
        let vRaw = cElem.firstChild(named: "v")?.stringValue ?? ""
        let resolvedValue: String

        switch cellType {
        case "s":
            if let idx = Int(vRaw.trimmingCharacters(in: .whitespacesAndNewlines)),
               idx >= 0, idx < sharedStrings.count {
                resolvedValue = sharedStrings[idx]
            } else {
                resolvedValue = vRaw
            }
        case "inlineStr":
            if let isElem = cElem.firstChild(named: "is") {
                resolvedValue = extractRichString(from: isElem)
            } else {
                resolvedValue = vRaw
            }
        case "b":
            let trimmed = vRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "1" || trimmed.lowercased() == "true" {
                resolvedValue = "TRUE"
            } else if trimmed == "0" || trimmed.lowercased() == "false" {
                resolvedValue = "FALSE"
            } else {
                resolvedValue = trimmed
            }
        case "str", "e":
            resolvedValue = vRaw
        default:
            resolvedValue = formatNumericValue(vRaw, styleKind: styleKind, date1904: date1904)
        }

        return SpreadsheetCell(value: resolvedValue, formula: resolvedFormula)
    }

    // MARK: - Shared Strings, Styles, Rels

    private static func parseSharedStrings(archive: ZipArchive) -> [String] {
        guard let data = archive.extractOptionalData(path: "xl/sharedStrings.xml"),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return []
        }
        return root.children(named: "si").map { extractRichString(from: $0) }
    }

    /// 提取 `<si>` 或 `<is>` 中的文本，自动过滤 `<rPh>` 拼音注音节点避免中文窜入拼音。
    private static func extractRichString(from container: XMLElement) -> String {
        var out = ""
        for child in container.childElements {
            switch child.ooxmlLocalName {
            case "t":
                if let s = child.stringValue { out.append(s) }
            case "r":
                for rChild in child.childElements where rChild.ooxmlLocalName == "t" {
                    if let s = rChild.stringValue { out.append(s) }
                }
            case "rPh", "phoneticPr":
                continue
            default:
                break
            }
        }
        return out.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static func parseWorkbookRels(archive: ZipArchive) -> [String: String] {
        guard let data = archive.extractOptionalData(path: "xl/_rels/workbook.xml.rels"),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return [:]
        }
        var map: [String: String] = [:]
        for rel in root.children(named: "Relationship") {
            if let id = rel.attr("Id"), let target = rel.attr("Target") {
                map[id] = target
            }
        }
        return map
    }

    private static func parseCellStyles(archive: ZipArchive) -> [CellStyleKind] {
        guard let data = archive.extractOptionalData(path: "xl/styles.xml"),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return []
        }

        var customFormats: [Int: String] = [:]
        if let numFmts = root.firstChild(named: "numFmts") {
            for nf in numFmts.children(named: "numFmt") {
                if let idStr = nf.attr("numFmtId"),
                   let id = Int(idStr),
                   let code = nf.attr("formatCode") {
                    customFormats[id] = code
                }
            }
        }

        guard let cellXfs = root.firstChild(named: "cellXfs") else {
            return []
        }

        var kinds: [CellStyleKind] = []
        for xf in cellXfs.children(named: "xf") {
            let numFmtId = xf.attr("numFmtId").flatMap { Int($0) } ?? 0
            let applyNumFmt = xf.attr("applyNumberFormat")
            if applyNumFmt == "0" {
                kinds.append(.general)
                continue
            }
            kinds.append(classifyNumberFormat(id: numFmtId, customCode: customFormats[numFmtId]))
        }
        return kinds
    }

    private static func classifyNumberFormat(id: Int, customCode: String?) -> CellStyleKind {
        // 内置百分比
        if id == 9 || id == 10 {
            return .percent
        }
        // 内置日期/时间格式 ID
        if (14...17).contains(id) || (27...36).contains(id) {
            return .date(hasTime: false)
        }
        if (18...22).contains(id) || (45...47).contains(id) {
            return .date(hasTime: true)
        }

        guard var code = customCode?.lowercased(), !code.isEmpty else {
            return .general
        }
        // 剥离颜色/条件标签如 [Red]、[$-804] 及引号内常量
        var cleaned = ""
        var inQuotes = false
        var inBracket = false
        for ch in code {
            if ch == "\"" { inQuotes.toggle(); continue }
            if inQuotes { continue }
            if ch == "[" { inBracket = true; continue }
            if ch == "]" { inBracket = false; continue }
            if !inBracket { cleaned.append(ch) }
        }
        code = cleaned

        if code.contains("%") {
            return .percent
        }
        let hasDateToken = code.contains("y") || code.contains("d") || code.contains("年") || code.contains("月")
        let hasTimeToken = code.contains("h") || code.contains("s")
        if hasDateToken || hasTimeToken {
            return .date(hasTime: hasTimeToken)
        }
        return .general
    }

    // MARK: - Numeric & Date Formatting

    private static func formatNumericValue(_ raw: String, styleKind: CellStyleKind, date1904: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let num = Double(trimmed), num.isFinite else {
            return trimmed
        }

        switch styleKind {
        case .date(let hasTime):
            if num >= 1 && num < 2_958_466 {
                return formatExcelSerialDate(num, date1904: date1904, includeTime: hasTime)
            }
            return cleanDoubleString(num)
        case .percent:
            return "\(cleanDoubleString(num * 100))%"
        case .general:
            return cleanDoubleString(num)
        }
    }

    private static func formatExcelSerialDate(_ serial: Double, date1904: Bool, includeTime: Bool) -> String {
        var days = Int(floor(serial))
        let fraction = max(0, serial - floor(serial))

        // Excel 1900 日期系统兼容 Lotus 1-2-3 将 1900-02-29 (serial=60) 视为存在
        let epochYear: Int
        let epochMonth: Int
        let epochDay: Int
        if date1904 {
            epochYear = 1904; epochMonth = 1; epochDay = 1
        } else {
            epochYear = 1899; epochMonth = 12; epochDay = 31
            if days >= 60 {
                days -= 1
            }
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseComps = DateComponents(year: epochYear, month: epochMonth, day: epochDay)
        guard let baseDate = cal.date(from: baseComps),
              let targetDate = cal.date(byAdding: .day, value: days, to: baseDate) else {
            return cleanDoubleString(serial)
        }

        var totalSeconds = Int((fraction * 86400.0).rounded())
        var finalDate = targetDate
        if totalSeconds >= 86400 {
            finalDate = cal.date(byAdding: .day, value: 1, to: targetDate) ?? targetDate
            totalSeconds -= 86400
        }

        let dc = cal.dateComponents([.year, .month, .day], from: finalDate)
        let y = dc.year ?? 1970
        let m = dc.month ?? 1
        let d = dc.day ?? 1

        if includeTime || totalSeconds > 0 {
            let hh = totalSeconds / 3600
            let mm = (totalSeconds % 3600) / 60
            let ss = totalSeconds % 60
            return String(format: "%04d-%02d-%02d %02d:%02d:%02d", y, m, d, hh, mm, ss)
        } else {
            return String(format: "%04d-%02d-%02d", y, m, d)
        }
    }

    private static func cleanDoubleString(_ val: Double) -> String {
        if abs(val) < 1e15 && val.rounded() == val {
            return String(format: "%.0f", val)
        }
        // 消除 IEEE-754 浮点尾数噪声（如 0.30000000000000004 -> 0.3）
        let formatted = String(format: "%.12g", val)
        return formatted
    }

    // MARK: - Cell Coordinate & Shared Formula Translation

    public static func parseCellReference(_ ref: String) -> (row: Int, col: Int)? {
        var col = 0
        var hasCol = false
        var rowStr = ""
        for ch in ref {
            if ch == "$" { continue }
            if ch.isASCII && ch.isLetter {
                guard rowStr.isEmpty, let ascii = ch.uppercased().first?.asciiValue else { return nil }
                col = col * 26 + Int(ascii - 64)
                hasCol = true
            } else if ch.isASCII && ch.isNumber {
                rowStr.append(ch)
            } else {
                return nil
            }
        }
        guard hasCol, let r1 = Int(rowStr), r1 >= 1 else { return nil }
        return (row: r1 - 1, col: col - 1)
    }

    public static func columnIndexToLetters(_ index: Int) -> String {
        guard index >= 0 else { return "?" }
        var n = index + 1
        var chars: [Character] = []
        while n > 0 {
            let rem = (n - 1) % 26
            chars.append(Character(UnicodeScalar(65 + rem)!))
            n = (n - 1) / 26
        }
        return String(chars.reversed())
    }

    /// 将 Excel 共享公式（Shared Formula）的相对单元格坐标按 (dRow, dCol) 偏移，保留 `$` 绝对引用、字符串字面量与工作表名。
    public static func translateSharedFormula(_ formula: String, dRow: Int, dCol: Int) -> String {
        if dRow == 0 && dCol == 0 { return formula }
        let chars = Array(formula)
        let n = chars.count
        var i = 0
        var out = ""
        out.reserveCapacity(n + 8)

        while i < n {
            let ch = chars[i]
            // 1. 双引号字符串字面量原样跳过
            if ch == "\"" {
                out.append(ch)
                i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "\"" {
                        if i + 1 < n && chars[i + 1] == "\"" {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            // 2. 单引号工作表名原样跳过
            if ch == "'" {
                out.append(ch)
                i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "'" {
                        if i + 1 < n && chars[i + 1] == "'" {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }

            // 3. 尝试匹配单元格引用 ($)?[A-Z]{1,3}($)?[1-9][0-9]*
            let prevIsIdent: Bool = {
                guard i > 0 else { return false }
                let p = chars[i - 1]
                return p.isLetter || p.isNumber || p == "_" || p == "."
            }()

            if !prevIsIdent && (ch == "$" || (ch.isASCII && ch.isUppercase)) {
                var cur = i
                var colAbs = false
                if chars[cur] == "$" {
                    colAbs = true
                    cur += 1
                }
                let colStart = cur
                while cur < n && chars[cur].isASCII && chars[cur].isUppercase && (cur - colStart) < 4 {
                    cur += 1
                }
                let colLen = cur - colStart
                if (1...3).contains(colLen) {
                    var rowAbs = false
                    if cur < n && chars[cur] == "$" {
                        rowAbs = true
                        cur += 1
                    }
                    let rowStart = cur
                    if cur < n && chars[cur].isASCII && chars[cur] >= "1" && chars[cur] <= "9" {
                        while cur < n && chars[cur].isASCII && chars[cur].isNumber {
                            cur += 1
                        }
                        let nextIsIdentOrFunc: Bool = {
                            guard cur < n else { return false }
                            let nx = chars[cur]
                            return nx.isLetter || nx.isNumber || nx == "_" || nx == "("
                        }()

                        if !nextIsIdentOrFunc {
                            let colLetters = String(chars[colStart..<(colStart + colLen)])
                            let rowDigits = String(chars[rowStart..<cur])
                            if let baseCoord = parseCellReference("\(colLetters)\(rowDigits)") {
                                let newCol = max(0, colAbs ? baseCoord.col : baseCoord.col + dCol)
                                let newRow = max(0, rowAbs ? baseCoord.row : baseCoord.row + dRow)
                                if colAbs { out.append("$") }
                                out.append(columnIndexToLetters(newCol))
                                if rowAbs { out.append("$") }
                                out.append(String(newRow + 1))
                                i = cur
                                continue
                            }
                        }
                    }
                }
            }

            out.append(ch)
            i += 1
        }
        return out
    }

    // MARK: - CSV / TSV Parser (UTF-8 & GB18030 Auto-Detection + RFC 4180)

    public static func parseCSV(data: Data, defaultDelimiter: Character? = nil) -> SpreadsheetWorkbook {
        let text = decodeCSVText(data: data)
        guard !text.isEmpty else { return .empty }

        let delimiter = defaultDelimiter ?? detectCSVDelimiter(in: text)
        var rows: [[SpreadsheetCell]] = []
        var currentRow: [SpreadsheetCell] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        let n = chars.count

        // 跳过 UTF-8 BOM
        if n > 0 && chars[0] == "\u{FEFF}" {
            i = 1
        }

        while i < n {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < n && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                        i += 1
                        continue
                    }
                } else {
                    if ch == "\r\n" || ch == "\r" {
                        currentField.append("\n")
                    } else {
                        currentField.append(ch)
                    }
                    i += 1
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                    i += 1
                } else if ch == delimiter {
                    currentRow.append(makeCSVCell(currentField))
                    currentField = ""
                    i += 1
                } else if ch == "\r" || ch == "\n" || ch == "\r\n" {
                    currentRow.append(makeCSVCell(currentField))
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                    i += 1
                } else {
                    currentField.append(ch)
                    i += 1
                }
            }
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(makeCSVCell(currentField))
            rows.append(currentRow)
        }

        // 移除末尾全空行
        while let last = rows.last, last.allSatisfy({ $0.isEmpty }) {
            rows.removeLast()
        }

        let maxCols = rows.map(\.count).max() ?? 0
        if maxCols > 0 {
            for idx in 0..<rows.count where rows[idx].count < maxCols {
                rows[idx].append(contentsOf: Array(repeating: .empty, count: maxCols - rows[idx].count))
            }
        }

        let sheet = SpreadsheetSheet(
            name: "CSV 数据表",
            isHidden: false,
            rows: rows,
            mergedRanges: []
        )
        return SpreadsheetWorkbook(sheets: rows.isEmpty ? [] : [sheet])
    }

    private static func makeCSVCell(_ raw: String) -> SpreadsheetCell {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        if trimmed.hasPrefix("=") && trimmed.count > 1 {
            return SpreadsheetCell(value: trimmed, formula: trimmed)
        }
        return SpreadsheetCell(value: trimmed, formula: nil)
    }

    private static func decodeCSVText(data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        // Windows Excel 导出的中文 CSV 常为 GBK / GB18030
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return gb
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func detectCSVDelimiter(in text: String) -> Character {
        let firstLine = text.prefix(4096).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let candidates: [Character] = [",", "\t", ";"]
        var best: Character = ","
        var bestCount = 0
        for cand in candidates {
            let cnt = firstLine.filter { $0 == cand }.count
            if cnt > bestCount {
                bestCount = cnt
                best = cand
            }
        }
        return best
    }
}
