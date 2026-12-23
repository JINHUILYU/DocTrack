import Foundation

public enum SpreadsheetAlignmentMode: Equatable, Hashable, Sendable {
    case autoPrimaryKey
    case primaryKeyColumn(Int)
    case contentSimilarity
    case strictRowNumber

    public var pickerLabel: String {
        switch self {
        case .autoPrimaryKey:
            return "自动识别主键列"
        case .primaryKeyColumn(let col):
            return "指定主键：列 \(SpreadsheetParser.columnIndexToLetters(col))"
        case .contentSimilarity:
            return "按行内容智能对齐（无主键）"
        case .strictRowNumber:
            return "按绝对行号 1:1 对比"
        }
    }
}

public enum SpreadsheetColumnStatus: Equatable, Sendable {
    case unchanged
    case added
    case deleted
    case renamed(oldHeader: String)
}

public struct AlignedSpreadsheetColumn: Equatable, Sendable, Identifiable {
    public let id: Int
    public let oldColIndex: Int?
    public let newColIndex: Int?
    public let columnLetter: String
    public let headerTitle: String
    public let status: SpreadsheetColumnStatus
    public let isPrimaryKey: Bool
}

public enum SpreadsheetCellChangeKind: Equatable, Sendable {
    case unchanged
    case added
    case deleted
    /// 普通单元格值修改（两侧均无公式）
    case valueChanged
    /// 公式本身被修改（或新增/移除公式），且显示值也变化
    case formulaAndValueChanged
    /// 公式本身被修改，但当前缓存计算值相同
    case formulaOnlyChanged
    /// 公式未变，仅因上游引用数据变化导致缓存计算值更新
    case formulaRecalculated

    public var isChanged: Bool {
        self != .unchanged
    }

    public var hasFormulaDiff: Bool {
        self == .formulaAndValueChanged || self == .formulaOnlyChanged
    }
}

public struct SpreadsheetCellDiff: Equatable, Sendable, Identifiable {
    public let id: Int
    public let oldCell: SpreadsheetCell
    public let newCell: SpreadsheetCell
    public let kind: SpreadsheetCellChangeKind
    public let valueSegments: [DiffSegment]
}

public enum SpreadsheetRowStatus: Equatable, Sendable {
    case header
    case unchanged
    case added
    case deleted
    case modified
    case moved
}

public struct SpreadsheetRowDiff: Equatable, Sendable, Identifiable {
    public let id: Int
    /// 1-based Excel 行号
    public let oldRowNumber: Int?
    public let newRowNumber: Int?
    public let primaryKeyValue: String?
    public let status: SpreadsheetRowStatus
    public let cells: [SpreadsheetCellDiff]

    public var hasChanges: Bool {
        switch status {
        case .added, .deleted, .modified, .moved:
            return true
        case .header:
            return cells.contains(where: { $0.kind.isChanged })
        case .unchanged:
            return false
        }
    }
}

public enum SheetChangeStatus: Equatable, Sendable {
    case unchanged
    case modified
    case added
    case deleted
}

public struct CandidateKeyColumn: Equatable, Hashable, Sendable, Identifiable {
    public var id: Int { colIndex }
    public let colIndex: Int
    public let letter: String
    public let headerName: String

    public var displayTitle: String {
        headerName.isEmpty ? "列 \(letter)" : "列 \(letter)：\(headerName)"
    }
}

public struct SpreadsheetSheetDiff: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let sheetStatus: SheetChangeStatus
    public let appliedMode: SpreadsheetAlignmentMode
    /// 实际生效的主键列（基于新表列索引，若表为删除表则为旧表列索引）
    public let effectiveKeyNewCol: Int?
    public let alignmentSummary: String
    public let candidateColumns: [CandidateKeyColumn]
    public let columns: [AlignedSpreadsheetColumn]
    public let rows: [SpreadsheetRowDiff]
    public let addedRowCount: Int
    public let deletedRowCount: Int
    public let modifiedRowCount: Int
    public let movedRowCount: Int
    public let formulaChangeCount: Int
    public let recalculatedCount: Int

    public var totalChangedRows: Int {
        addedRowCount + deletedRowCount + modifiedRowCount + movedRowCount
    }
}

public struct SpreadsheetWorkbookDiff: Equatable, Sendable {
    public let sheets: [SpreadsheetSheetDiff]

    public var totalChangedSheets: Int {
        sheets.filter { $0.sheetStatus != .unchanged }.count
    }

    public var totalAddedRows: Int {
        sheets.reduce(0) { $0 + $1.addedRowCount }
    }

    public var totalDeletedRows: Int {
        sheets.reduce(0) { $0 + $1.deletedRowCount }
    }

    public var totalModifiedRows: Int {
        sheets.reduce(0) { $0 + $1.modifiedRowCount }
    }

    public var totalFormulaChanges: Int {
        sheets.reduce(0) { $0 + $1.formulaChangeCount }
    }

    public var isIdentical: Bool {
        sheets.allSatisfy { $0.sheetStatus == .unchanged && $0.totalChangedRows == 0 }
    }
}

/// Excel (.xlsx / .xlsm) 与 CSV 智能主键对齐 + 列头对齐 + 公式/计算值双对比引擎
public enum SpreadsheetDiffEngine {

    public static func compare(
        old oldWB: SpreadsheetWorkbook,
        new newWB: SpreadsheetWorkbook,
        sheetModes: [String: SpreadsheetAlignmentMode] = [:]
    ) -> SpreadsheetWorkbookDiff {
        var oldByName: [String: SpreadsheetSheet] = [:]
        for s in oldWB.sheets { oldByName[s.name] = s }

        var newByName: [String: SpreadsheetSheet] = [:]
        for s in newWB.sheets { newByName[s.name] = s }

        var orderedNames: [String] = []
        for s in newWB.sheets where !orderedNames.contains(s.name) {
            orderedNames.append(s.name)
        }
        for s in oldWB.sheets where !orderedNames.contains(s.name) {
            orderedNames.append(s.name)
        }

        let sheetDiffs: [SpreadsheetSheetDiff] = orderedNames.map { sheetName in
            let mode = sheetModes[sheetName] ?? .autoPrimaryKey
            let oSheet = oldByName[sheetName]
            let nSheet = newByName[sheetName]
            return compareSheet(name: sheetName, old: oSheet, new: nSheet, mode: mode)
        }

        return SpreadsheetWorkbookDiff(sheets: sheetDiffs)
    }

    // MARK: - Single Sheet Comparison

    public static func compareSheet(
        name: String,
        old oldSheet: SpreadsheetSheet?,
        new newSheet: SpreadsheetSheet?,
        mode: SpreadsheetAlignmentMode = .autoPrimaryKey
    ) -> SpreadsheetSheetDiff {
        // 1. 新增整张工作表
        if oldSheet == nil, let nSheet = newSheet {
            return makeSingleSideSheetDiff(name: name, sheet: nSheet, isAdded: true, mode: mode)
        }
        // 2. 删除整张工作表
        if newSheet == nil, let oSheet = oldSheet {
            return makeSingleSideSheetDiff(name: name, sheet: oSheet, isAdded: false, mode: mode)
        }
        guard let oSheet = oldSheet, let nSheet = newSheet else {
            return SpreadsheetSheetDiff(
                name: name,
                sheetStatus: .unchanged,
                appliedMode: mode,
                effectiveKeyNewCol: nil,
                alignmentSummary: "空工作表",
                candidateColumns: [],
                columns: [],
                rows: [],
                addedRowCount: 0,
                deletedRowCount: 0,
                modifiedRowCount: 0,
                movedRowCount: 0,
                formulaChangeCount: 0,
                recalculatedCount: 0
            )
        }

        let oldHeaderRow = detectHeaderRowIndex(in: oSheet.rows)
        let newHeaderRow = detectHeaderRowIndex(in: nSheet.rows)
        let candidateCols = extractCandidateColumns(from: nSheet.rows, headerRow: newHeaderRow)

        // 3. 列对齐（避免中间插入/删除一列导致右侧所有列错位标红）
        let rawAlignedCols = alignColumns(
            oldRows: oSheet.rows,
            oldHeaderIdx: oldHeaderRow,
            newRows: nSheet.rows,
            newHeaderIdx: newHeaderRow,
            strictPositional: mode == .strictRowNumber
        )

        // 4. 确定主键列对 (oldKeyCol, newKeyCol)
        let resolvedKey: (alignedColIdx: Int, oldCol: Int, newCol: Int, reason: String)? = resolvePrimaryKey(
            mode: mode,
            alignedCols: rawAlignedCols,
            oldRows: oSheet.rows,
            oldDataStart: (oldHeaderRow ?? -1) + 1,
            newRows: nSheet.rows,
            newDataStart: (newHeaderRow ?? -1) + 1
        )

        let alignedCols: [AlignedSpreadsheetColumn] = rawAlignedCols.enumerated().map { idx, col in
            AlignedSpreadsheetColumn(
                id: idx,
                oldColIndex: col.oldColIndex,
                newColIndex: col.newColIndex,
                columnLetter: col.columnLetter,
                headerTitle: col.headerTitle,
                status: col.status,
                isPrimaryKey: resolvedKey?.alignedColIdx == idx
            )
        }

        let alignmentSummary: String
        switch mode {
        case .strictRowNumber:
            alignmentSummary = "按绝对行号 1:1 顺序对比"
        case .contentSimilarity:
            alignmentSummary = "按整行内容相似度 (LCS) 智能对齐行"
        case .primaryKeyColumn(let requestedNewCol):
            if let rk = resolvedKey {
                alignmentSummary = rk.reason
            } else {
                let letter = SpreadsheetParser.columnIndexToLetters(requestedNewCol)
                alignmentSummary = "列 \(letter) 在旧版无对应列，已回退为按行内容智能对齐"
            }
        case .autoPrimaryKey:
            if let rk = resolvedKey {
                alignmentSummary = rk.reason
            } else {
                alignmentSummary = "未检测到唯一主键列，已自动启用整行内容智能对齐（插删行不产生级联错位）"
            }
        }

        // 5. 对齐表头区与数据区行
        var rowDiffs: [SpreadsheetRowDiff] = []
        let oldDataStart = (oldHeaderRow ?? -1) + 1
        let newDataStart = (newHeaderRow ?? -1) + 1

        // 5a. 表头及表头上方标题行对比
        if oldDataStart > 0 || newDataStart > 0 {
            let maxPre = max(oldDataStart, newDataStart)
            for r in 0..<maxPre {
                let oIdx: Int? = (r < oldDataStart && r < oSheet.rows.count) ? r : nil
                let nIdx: Int? = (r < newDataStart && r < nSheet.rows.count) ? r : nil
                let isActualHeader = (oIdx != nil && oIdx == oldHeaderRow) || (nIdx != nil && nIdx == newHeaderRow)
                let built = buildAlignedRowDiff(
                    id: rowDiffs.count,
                    oldRowIndex: oIdx,
                    oldRows: oSheet.rows,
                    newRowIndex: nIdx,
                    newRows: nSheet.rows,
                    alignedCols: alignedCols,
                    keyValue: nil,
                    forceHeader: isActualHeader,
                    wasMoved: false
                )
                rowDiffs.append(built)
            }
        }

        // 5b. 数据行对齐
        let oldDataIndices = (oldDataStart < oSheet.rows.count) ? Array(oldDataStart..<oSheet.rows.count) : []
        let newDataIndices = (newDataStart < nSheet.rows.count) ? Array(newDataStart..<nSheet.rows.count) : []

        let dataPairs: [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)]
        if mode == .strictRowNumber {
            dataPairs = alignRowsByStrictIndex(oldIndices: oldDataIndices, newIndices: newDataIndices)
        } else if let rk = resolvedKey {
            dataPairs = alignRowsByPrimaryKey(
                oldRows: oSheet.rows,
                oldIndices: oldDataIndices,
                oldKeyCol: rk.oldCol,
                newRows: nSheet.rows,
                newIndices: newDataIndices,
                newKeyCol: rk.newCol,
                alignedCols: alignedCols
            )
        } else {
            dataPairs = alignRowsByContentLCS(
                oldRows: oSheet.rows,
                oldIndices: oldDataIndices,
                newRows: nSheet.rows,
                newIndices: newDataIndices,
                alignedCols: alignedCols
            )
        }

        for pair in dataPairs {
            let built = buildAlignedRowDiff(
                id: rowDiffs.count,
                oldRowIndex: pair.oldIdx,
                oldRows: oSheet.rows,
                newRowIndex: pair.newIdx,
                newRows: nSheet.rows,
                alignedCols: alignedCols,
                keyValue: pair.key,
                forceHeader: false,
                wasMoved: pair.moved
            )
            rowDiffs.append(built)
        }

        // 6. 汇总统计指标
        var addedRows = 0
        var deletedRows = 0
        var modifiedRows = 0
        var movedRows = 0
        var formulaChanges = 0
        var recalcChanges = 0
        var headerModified = false

        for rd in rowDiffs {
            switch rd.status {
            case .added: addedRows += 1
            case .deleted: deletedRows += 1
            case .modified: modifiedRows += 1
            case .moved: movedRows += 1
            case .header:
                if rd.cells.contains(where: { $0.kind.isChanged }) {
                    headerModified = true
                }
            case .unchanged:
                break
            }
            for cell in rd.cells {
                if cell.kind.hasFormulaDiff {
                    formulaChanges += 1
                } else if cell.kind == .formulaRecalculated {
                    recalcChanges += 1
                }
            }
        }

        let colStructuralChanged = alignedCols.contains { $0.status != .unchanged }
        let hasAnyChange = addedRows > 0 || deletedRows > 0 || modifiedRows > 0
            || movedRows > 0 || headerModified || colStructuralChanged

        return SpreadsheetSheetDiff(
            name: name,
            sheetStatus: hasAnyChange ? .modified : .unchanged,
            appliedMode: mode,
            effectiveKeyNewCol: resolvedKey?.newCol,
            alignmentSummary: alignmentSummary,
            candidateColumns: candidateCols,
            columns: alignedCols,
            rows: rowDiffs,
            addedRowCount: addedRows,
            deletedRowCount: deletedRows,
            modifiedRowCount: modifiedRows,
            movedRowCount: movedRows,
            formulaChangeCount: formulaChanges,
            recalculatedCount: recalcChanges
        )
    }

    // MARK: - Header Detection & Column Alignment

    private static func detectHeaderRowIndex(in rows: [[SpreadsheetCell]]) -> Int? {
        guard !rows.isEmpty else { return nil }
        let scanLimit = min(rows.count, 5)
        var bestIdx: Int?
        var bestNonEmpty = 0

        for r in 0..<scanLimit {
            let nonEmpty = rows[r].filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if nonEmpty.isEmpty { continue }
            // 若第 1 行仅有一个合并大标题单元格（如“XXX需求清单”），而第 2 行有多个列头，则以第 2 行为表头
            if nonEmpty.count == 1 && r + 1 < scanLimit {
                let nextNonEmpty = rows[r + 1].filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if nextNonEmpty.count >= 2 {
                    return r + 1
                }
            }
            if nonEmpty.count > bestNonEmpty {
                bestNonEmpty = nonEmpty.count
                bestIdx = r
                if nonEmpty.count >= 2 {
                    return r
                }
            }
        }
        return bestIdx
    }

    private static func extractCandidateColumns(
        from rows: [[SpreadsheetCell]],
        headerRow: Int?
    ) -> [CandidateKeyColumn] {
        let colCount = rows.first?.count ?? 0
        guard colCount > 0 else { return [] }
        return (0..<colCount).map { c in
            let letter = SpreadsheetParser.columnIndexToLetters(c)
            let header: String
            if let hr = headerRow, hr < rows.count, c < rows[hr].count {
                header = rows[hr][c].value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                header = ""
            }
            return CandidateKeyColumn(colIndex: c, letter: letter, headerName: header)
        }
    }

    private static func alignColumns(
        oldRows: [[SpreadsheetCell]],
        oldHeaderIdx: Int?,
        newRows: [[SpreadsheetCell]],
        newHeaderIdx: Int?,
        strictPositional: Bool
    ) -> [AlignedSpreadsheetColumn] {
        let oldColCount = oldRows.first?.count ?? 0
        let newColCount = newRows.first?.count ?? 0
        let maxCols = max(oldColCount, newColCount)
        guard maxCols > 0 else { return [] }

        let oldHeaders: [String] = (0..<oldColCount).map { c in
            guard let hr = oldHeaderIdx, hr < oldRows.count, c < oldRows[hr].count else { return "" }
            return oldRows[hr][c].value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let newHeaders: [String] = (0..<newColCount).map { c in
            guard let hr = newHeaderIdx, hr < newRows.count, c < newRows[hr].count else { return "" }
            return newRows[hr][c].value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let hasMeaningfulHeaders = !strictPositional
            && oldHeaders.filter({ !$0.isEmpty }).count >= 2
            && newHeaders.filter({ !$0.isEmpty }).count >= 2

        if !hasMeaningfulHeaders {
            return (0..<maxCols).map { c in
                let hasOld = c < oldColCount
                let hasNew = c < newColCount
                let letter = SpreadsheetParser.columnIndexToLetters(c)
                let title = hasNew ? newHeaders[c] : (hasOld ? oldHeaders[c] : "")
                let status: SpreadsheetColumnStatus
                if hasOld && hasNew {
                    if !oldHeaders[c].isEmpty && !newHeaders[c].isEmpty && oldHeaders[c] != newHeaders[c] {
                        status = .renamed(oldHeader: oldHeaders[c])
                    } else {
                        status = .unchanged
                    }
                } else if hasNew {
                    status = .added
                } else {
                    status = .deleted
                }
                return AlignedSpreadsheetColumn(
                    id: c,
                    oldColIndex: hasOld ? c : nil,
                    newColIndex: hasNew ? c : nil,
                    columnLetter: letter,
                    headerTitle: title,
                    status: status,
                    isPrimaryKey: false
                )
            }
        }

        // 基于非空列头名称 Myers 对齐，支持识别中间新增列 / 删除列 / 重命名列
        let normalizedOld = oldHeaders.enumerated().map { idx, h in
            h.isEmpty ? "__EMPTY_COL_\(idx)__" : h
        }
        let normalizedNew = newHeaders.enumerated().map { idx, h in
            h.isEmpty ? "__EMPTY_COL_\(idx)__" : h
        }
        let edits = TextDiff.diffElements(normalizedOld, normalizedNew)

        var out: [AlignedSpreadsheetColumn] = []
        var delCols: [Int] = []
        var insCols: [Int] = []

        func flushColHunk() {
            let pairCount = min(delCols.count, insCols.count)
            // 仅当删除与新增列数相等（典型原地重命名列头）时配对为重命名，否则标记为删除列 / 新增列
            if delCols.count == insCols.count {
                for k in 0..<pairCount {
                    let oc = delCols[k]
                    let nc = insCols[k]
                    let letter = SpreadsheetParser.columnIndexToLetters(nc)
                    let oTitle = oldHeaders[oc]
                    let nTitle = newHeaders[nc]
                    let st: SpreadsheetColumnStatus = (oTitle != nTitle && !oTitle.isEmpty)
                        ? .renamed(oldHeader: oTitle)
                        : .unchanged
                    out.append(AlignedSpreadsheetColumn(
                        id: out.count,
                        oldColIndex: oc,
                        newColIndex: nc,
                        columnLetter: letter,
                        headerTitle: nTitle,
                        status: st,
                        isPrimaryKey: false
                    ))
                }
            } else {
                for oc in delCols {
                    let letter = SpreadsheetParser.columnIndexToLetters(oc)
                    out.append(AlignedSpreadsheetColumn(
                        id: out.count,
                        oldColIndex: oc,
                        newColIndex: nil,
                        columnLetter: "-\(letter)",
                        headerTitle: oldHeaders[oc],
                        status: .deleted,
                        isPrimaryKey: false
                    ))
                }
                for nc in insCols {
                    let letter = SpreadsheetParser.columnIndexToLetters(nc)
                    out.append(AlignedSpreadsheetColumn(
                        id: out.count,
                        oldColIndex: nil,
                        newColIndex: nc,
                        columnLetter: letter,
                        headerTitle: newHeaders[nc],
                        status: .added,
                        isPrimaryKey: false
                    ))
                }
            }
            delCols.removeAll()
            insCols.removeAll()
        }

        for edit in edits {
            switch edit {
            case .equal(let oc, let nc, _):
                flushColHunk()
                out.append(AlignedSpreadsheetColumn(
                    id: out.count,
                    oldColIndex: oc,
                    newColIndex: nc,
                    columnLetter: SpreadsheetParser.columnIndexToLetters(nc),
                    headerTitle: newHeaders[nc],
                    status: .unchanged,
                    isPrimaryKey: false
                ))
            case .delete(let oc, _):
                delCols.append(oc)
            case .insert(let nc, _):
                insCols.append(nc)
            }
        }
        flushColHunk()
        return out
    }

    // MARK: - Primary Key Auto-Detection & Resolution

    private static func resolvePrimaryKey(
        mode: SpreadsheetAlignmentMode,
        alignedCols: [AlignedSpreadsheetColumn],
        oldRows: [[SpreadsheetCell]],
        oldDataStart: Int,
        newRows: [[SpreadsheetCell]],
        newDataStart: Int
    ) -> (alignedColIdx: Int, oldCol: Int, newCol: Int, reason: String)? {
        switch mode {
        case .strictRowNumber, .contentSimilarity:
            return nil
        case .primaryKeyColumn(let targetNewCol):
            guard let idx = alignedCols.firstIndex(where: { $0.newColIndex == targetNewCol }),
                  let oc = alignedCols[idx].oldColIndex,
                  let nc = alignedCols[idx].newColIndex else {
                return nil
            }
            let title = alignedCols[idx].headerTitle
            let label = title.isEmpty
                ? "列 \(alignedCols[idx].columnLetter)"
                : "列 \(alignedCols[idx].columnLetter)（\(title)）"
            return (idx, oc, nc, "已按指定主键 \(label) 对齐行")

        case .autoPrimaryKey:
            guard oldRows.count - oldDataStart >= 2 || newRows.count - newDataStart >= 2 else {
                return nil
            }

            let idKeywords = [
                "id", "编号", "标识", "编码", "单号", "工号", "学号", "代码", "货号",
                "sku", "key", "code", "object identifier", "req", "hlr", "llr"
            ]

            var bestCandidate: (idx: Int, oc: Int, nc: Int, score: Double, label: String)?

            for (idx, col) in alignedCols.enumerated() {
                guard let oc = col.oldColIndex, let nc = col.newColIndex else { continue }

                let oldVals = extractKeyValues(rows: oldRows, startRow: oldDataStart, col: oc)
                let newVals = extractKeyValues(rows: newRows, startRow: newDataStart, col: nc)
                guard oldVals.nonEmpty.count >= 2 && newVals.nonEmpty.count >= 2 else { continue }

                let oldFillRatio = Double(oldVals.nonEmpty.count) / Double(max(1, oldVals.total))
                let newFillRatio = Double(newVals.nonEmpty.count) / Double(max(1, newVals.total))
                guard oldFillRatio >= 0.65 && newFillRatio >= 0.65 else { continue }

                let oldSet = Set(oldVals.nonEmpty)
                let newSet = Set(newVals.nonEmpty)
                let oldUniqueRatio = Double(oldSet.count) / Double(oldVals.nonEmpty.count)
                let newUniqueRatio = Double(newSet.count) / Double(newVals.nonEmpty.count)
                guard oldUniqueRatio >= 0.90 && newUniqueRatio >= 0.90 else { continue }

                let sharedCount = oldSet.intersection(newSet).count
                let overlapRatio = Double(sharedCount) / Double(min(oldSet.count, newSet.count))
                guard overlapRatio >= 0.25 else { continue }

                // 检查是否为纯自增行序号 1, 2, 3...（自增序号在中间插入行后会整体重排，不宜优先于稳定业务主键）
                let isPureSequentialInts = isSequentialIntegers(oldVals.nonEmpty)
                    && isSequentialIntegers(newVals.nonEmpty)

                let lowerHeader = col.headerTitle.lowercased()
                let hasIdKeyword = idKeywords.contains { lowerHeader.contains($0) }
                let isLeftmostCols = nc <= 2

                var score = (oldUniqueRatio + newUniqueRatio) * 0.35
                    + overlapRatio * 0.30
                    + (hasIdKeyword ? 0.35 : 0.0)
                    + (isLeftmostCols ? 0.12 : 0.0)
                if isPureSequentialInts {
                    score -= 0.45
                }

                guard score >= 0.62 else { continue }

                let label = col.headerTitle.isEmpty
                    ? "列 \(col.columnLetter)"
                    : "列 \(col.columnLetter)（\(col.headerTitle)）"
                if bestCandidate == nil || score > bestCandidate!.score {
                    bestCandidate = (idx, oc, nc, score, label)
                }
            }

            if let winner = bestCandidate {
                return (
                    winner.idx,
                    winner.oc,
                    winner.nc,
                    "已自动按主键 \(winner.label) 智能对齐行（插入/删除行不会导致后续行错位）"
                )
            }
            return nil
        }
    }

    private static func extractKeyValues(
        rows: [[SpreadsheetCell]],
        startRow: Int,
        col: Int
    ) -> (nonEmpty: [String], total: Int) {
        guard startRow < rows.count else { return ([], 0) }
        var vals: [String] = []
        var nonBlankRowCount = 0
        for r in startRow..<rows.count {
            let row = rows[r]
            if row.allSatisfy({ $0.isEmpty }) { continue }
            nonBlankRowCount += 1
            if col < row.count {
                let v = row[col].value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty {
                    vals.append(v)
                }
            }
        }
        return (vals, nonBlankRowCount)
    }

    private static func isSequentialIntegers(_ values: [String]) -> Bool {
        guard values.count >= 2 else { return false }
        for (i, v) in values.enumerated() {
            guard let num = Int(v), num == i + 1 else {
                return false
            }
        }
        return true
    }

    // MARK: - Row Alignment Strategies

    private static func alignRowsByStrictIndex(
        oldIndices: [Int],
        newIndices: [Int]
    ) -> [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)] {
        let count = max(oldIndices.count, newIndices.count)
        return (0..<count).map { k in
            let o = k < oldIndices.count ? oldIndices[k] : nil
            let n = k < newIndices.count ? newIndices[k] : nil
            return (o, n, nil, false)
        }
    }

    /// 按主键列对齐数据行：
    /// - 相同主键精确配对（若存在少量重复主键则按出现次序 `key#0`, `key#1` 配对）；
    /// - 被删除的旧行插入在其前置锚点之后，保持上下文可读性；
    /// - 无主键值的分隔行/备注行按相邻锚点区间做局部内容对齐；
    /// - 检测跨锚点移动的行（`wasMoved = true`）。
    private static func alignRowsByPrimaryKey(
        oldRows: [[SpreadsheetCell]],
        oldIndices: [Int],
        oldKeyCol: Int,
        newRows: [[SpreadsheetCell]],
        newIndices: [Int],
        newKeyCol: Int,
        alignedCols: [AlignedSpreadsheetColumn]
    ) -> [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)] {
        var oldOccCount: [String: Int] = [:]
        var oldTokenByRow: [Int: String] = [:]
        var oldRowByToken: [String: Int] = [:]
        var oldDisplayKey: [Int: String] = [:]

        for oIdx in oldIndices {
            let rawKey = (oldKeyCol < oldRows[oIdx].count)
                ? oldRows[oIdx][oldKeyCol].value.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            if !rawKey.isEmpty {
                let occ = oldOccCount[rawKey, default: 0]
                oldOccCount[rawKey] = occ + 1
                let tok = "\(rawKey)\u{001F}\(occ)"
                oldTokenByRow[oIdx] = tok
                oldRowByToken[tok] = oIdx
                oldDisplayKey[oIdx] = rawKey
            }
        }

        var newOccCount: [String: Int] = [:]
        var matchedOldToNew: [Int: Int] = [:]
        var matchedNewToOld: [Int: Int] = [:]
        var newDisplayKey: [Int: String] = [:]

        for nIdx in newIndices {
            let rawKey = (newKeyCol < newRows[nIdx].count)
                ? newRows[nIdx][newKeyCol].value.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            if !rawKey.isEmpty {
                newDisplayKey[nIdx] = rawKey
                let occ = newOccCount[rawKey, default: 0]
                newOccCount[rawKey] = occ + 1
                let tok = "\(rawKey)\u{001F}\(occ)"
                if let matchedOld = oldRowByToken[tok] {
                    matchedOldToNew[matchedOld] = nIdx
                    matchedNewToOld[nIdx] = matchedOld
                }
            }
        }

        // 用 Myers 在“双方共有的主键序列”上找出最长顺序保持锚点集，偏离顺序的主键标记为 moved
        let sharedOldOrder = oldIndices.filter { matchedOldToNew[$0] != nil }
        let sharedNewAsOld = newIndices.compactMap { matchedNewToOld[$0] }
        let orderEdits = TextDiff.diffElements(sharedOldOrder, sharedNewAsOld)
        var inOrderOldSet = Set<Int>()
        for e in orderEdits {
            if case .equal(_, _, let oIdx) = e {
                inOrderOldSet.insert(oIdx)
            }
        }

        // 构造输出序列：以新表顺序为主干，同时将未匹配（删除或无主键）的旧行按前置锚点归位对比
        var result: [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)] = []
        var oldPos = 0

        var pendingUnkeyedOld: [Int] = []
        var pendingUnkeyedNew: [Int] = []

        func flushUnkeyedGap() {
            guard !pendingUnkeyedOld.isEmpty || !pendingUnkeyedNew.isEmpty else { return }
            let alignedGap = alignRowsByContentLCS(
                oldRows: oldRows,
                oldIndices: pendingUnkeyedOld,
                newRows: newRows,
                newIndices: pendingUnkeyedNew,
                alignedCols: alignedCols
            )
            result.append(contentsOf: alignedGap)
            pendingUnkeyedOld.removeAll()
            pendingUnkeyedNew.removeAll()
        }

        for nIdx in newIndices {
            if let pairedOld = matchedNewToOld[nIdx] {
                let isInOrder = inOrderOldSet.contains(pairedOld)
                if isInOrder {
                    // 将 oldPos 推进到 pairedOld 之前的所有未匹配旧行
                    while oldPos < oldIndices.count && oldIndices[oldPos] < pairedOld {
                        let candOld = oldIndices[oldPos]
                        if matchedOldToNew[candOld] == nil {
                            if let delKey = oldDisplayKey[candOld] {
                                flushUnkeyedGap()
                                result.append((candOld, nil, delKey, false))
                            } else {
                                pendingUnkeyedOld.append(candOld)
                            }
                        }
                        oldPos += 1
                    }
                    if oldPos < oldIndices.count && oldIndices[oldPos] == pairedOld {
                        oldPos += 1
                    }
                }
                flushUnkeyedGap()
                result.append((pairedOld, nIdx, newDisplayKey[nIdx], !isInOrder))
            } else if let addedKey = newDisplayKey[nIdx] {
                flushUnkeyedGap()
                result.append((nil, nIdx, addedKey, false))
            } else {
                pendingUnkeyedNew.append(nIdx)
            }
        }

        // 收尾剩余未匹配的旧行
        while oldPos < oldIndices.count {
            let candOld = oldIndices[oldPos]
            if matchedOldToNew[candOld] == nil {
                if let delKey = oldDisplayKey[candOld] {
                    flushUnkeyedGap()
                    result.append((candOld, nil, delKey, false))
                } else {
                    pendingUnkeyedOld.append(candOld)
                }
            }
            oldPos += 1
        }
        flushUnkeyedGap()

        return result
    }

    private static func alignRowsByContentLCS(
        oldRows: [[SpreadsheetCell]],
        oldIndices: [Int],
        newRows: [[SpreadsheetCell]],
        newIndices: [Int],
        alignedCols: [AlignedSpreadsheetColumn]
    ) -> [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)] {
        if oldIndices.isEmpty {
            return newIndices.map { (nil, $0, nil, false) }
        }
        if newIndices.isEmpty {
            return oldIndices.map { ($0, nil, nil, false) }
        }

        let oldSigs = oldIndices.map { rowSignature(row: oldRows[$0], cols: alignedCols, useNewSide: false) }
        let newSigs = newIndices.map { rowSignature(row: newRows[$0], cols: alignedCols, useNewSide: true) }
        let edits = TextDiff.diffElements(oldSigs, newSigs)

        var out: [(oldIdx: Int?, newIdx: Int?, key: String?, moved: Bool)] = []
        var delBuf: [(pos: Int, sig: String)] = []
        var insBuf: [(pos: Int, sig: String)] = []

        func flushHunk() {
            guard !delBuf.isEmpty || !insBuf.isEmpty else { return }
            var startJ = 0
            var pairs: [(Int, Int)] = []

            for (i, dItem) in delBuf.enumerated() {
                var bestJ: Int?
                var bestScore = 0.0
                for j in startJ..<min(insBuf.count, startJ + 20) {
                    let sim = TextDiff.similarity(dItem.sig, insBuf[j].sig)
                    if sim > bestScore {
                        bestScore = sim
                        bestJ = j
                    }
                }
                if let j = bestJ, bestScore >= 0.38 {
                    pairs.append((i, j))
                    startJ = j + 1
                }
            }

            if pairs.isEmpty && delBuf.count == 1 && insBuf.count == 1
                && TextDiff.similarity(delBuf[0].sig, insBuf[0].sig) >= 0.20 {
                pairs = [(0, 0)]
            }

            var cd = 0
            var ci = 0
            for (pi, pj) in pairs {
                while cd < pi {
                    out.append((oldIndices[delBuf[cd].pos], nil, nil, false))
                    cd += 1
                }
                while ci < pj {
                    out.append((nil, newIndices[insBuf[ci].pos], nil, false))
                    ci += 1
                }
                out.append((oldIndices[delBuf[pi].pos], newIndices[insBuf[pj].pos], nil, false))
                cd = pi + 1
                ci = pj + 1
            }
            while cd < delBuf.count {
                out.append((oldIndices[delBuf[cd].pos], nil, nil, false))
                cd += 1
            }
            while ci < insBuf.count {
                out.append((nil, newIndices[insBuf[ci].pos], nil, false))
                ci += 1
            }
            delBuf.removeAll()
            insBuf.removeAll()
        }

        for edit in edits {
            switch edit {
            case .equal(let oPos, let nPos, _):
                flushHunk()
                out.append((oldIndices[oPos], newIndices[nPos], nil, false))
            case .delete(let oPos, let sig):
                delBuf.append((oPos, sig))
            case .insert(let nPos, let sig):
                insBuf.append((nPos, sig))
            }
        }
        flushHunk()
        return out
    }

    private static func rowSignature(
        row: [SpreadsheetCell],
        cols: [AlignedSpreadsheetColumn],
        useNewSide: Bool
    ) -> String {
        var parts: [String] = []
        parts.reserveCapacity(cols.count)
        for col in cols {
            let idxOpt = useNewSide ? col.newColIndex : col.oldColIndex
            if let idx = idxOpt, idx < row.count {
                let c = row[idx]
                parts.append(c.formula != nil ? "\(c.value)|\(c.formula!)" : c.value)
            } else {
                parts.append("")
            }
        }
        return parts.joined(separator: "\u{001F}")
    }

    // MARK: - Cell-Level Dual Formula & Value Diff

    private static func buildAlignedRowDiff(
        id: Int,
        oldRowIndex: Int?,
        oldRows: [[SpreadsheetCell]],
        newRowIndex: Int?,
        newRows: [[SpreadsheetCell]],
        alignedCols: [AlignedSpreadsheetColumn],
        keyValue: String?,
        forceHeader: Bool,
        wasMoved: Bool
    ) -> SpreadsheetRowDiff {
        let oldRow = oldRowIndex.flatMap { $0 < oldRows.count ? oldRows[$0] : nil }
        let newRow = newRowIndex.flatMap { $0 < newRows.count ? newRows[$0] : nil }

        if oldRow == nil, let nRow = newRow {
            let cells: [SpreadsheetCellDiff] = alignedCols.enumerated().map { cIdx, col in
                let nc = col.newColIndex.flatMap { $0 < nRow.count ? nRow[$0] : nil } ?? .empty
                return SpreadsheetCellDiff(
                    id: cIdx,
                    oldCell: .empty,
                    newCell: nc,
                    kind: nc.isEmpty ? .unchanged : .added,
                    valueSegments: nc.value.isEmpty ? [] : [DiffSegment(id: 0, kind: .insert, text: nc.value)]
                )
            }
            return SpreadsheetRowDiff(
                id: id,
                oldRowNumber: nil,
                newRowNumber: (newRowIndex ?? 0) + 1,
                primaryKeyValue: keyValue,
                status: forceHeader ? .header : .added,
                cells: cells
            )
        }

        if newRow == nil, let oRow = oldRow {
            let cells: [SpreadsheetCellDiff] = alignedCols.enumerated().map { cIdx, col in
                let oc = col.oldColIndex.flatMap { $0 < oRow.count ? oRow[$0] : nil } ?? .empty
                return SpreadsheetCellDiff(
                    id: cIdx,
                    oldCell: oc,
                    newCell: .empty,
                    kind: oc.isEmpty ? .unchanged : .deleted,
                    valueSegments: oc.value.isEmpty ? [] : [DiffSegment(id: 0, kind: .delete, text: oc.value)]
                )
            }
            return SpreadsheetRowDiff(
                id: id,
                oldRowNumber: (oldRowIndex ?? 0) + 1,
                newRowNumber: nil,
                primaryKeyValue: keyValue,
                status: forceHeader ? .header : .deleted,
                cells: cells
            )
        }

        var anyCellChanged = false
        let cells: [SpreadsheetCellDiff] = alignedCols.enumerated().map { cIdx, col in
            let oc: SpreadsheetCell = col.oldColIndex.flatMap { (o: Int) -> SpreadsheetCell? in
                guard let r = oldRow, o < r.count else { return nil }
                return r[o]
            } ?? .empty
            let nc: SpreadsheetCell = col.newColIndex.flatMap { (n: Int) -> SpreadsheetCell? in
                guard let r = newRow, n < r.count else { return nil }
                return r[n]
            } ?? .empty

            if col.status == .added {
                if !nc.isEmpty { anyCellChanged = true }
                return SpreadsheetCellDiff(
                    id: cIdx,
                    oldCell: .empty,
                    newCell: nc,
                    kind: nc.isEmpty ? .unchanged : .added,
                    valueSegments: nc.value.isEmpty ? [] : [DiffSegment(id: 0, kind: .insert, text: nc.value)]
                )
            }
            if col.status == .deleted {
                if !oc.isEmpty { anyCellChanged = true }
                return SpreadsheetCellDiff(
                    id: cIdx,
                    oldCell: oc,
                    newCell: .empty,
                    kind: oc.isEmpty ? .unchanged : .deleted,
                    valueSegments: oc.value.isEmpty ? [] : [DiffSegment(id: 0, kind: .delete, text: oc.value)]
                )
            }

            let cellDiff = compareSingleCell(id: cIdx, old: oc, new: nc)
            if cellDiff.kind.isChanged {
                anyCellChanged = true
            }
            return cellDiff
        }

        let rowStatus: SpreadsheetRowStatus
        if forceHeader {
            rowStatus = .header
        } else if anyCellChanged {
            rowStatus = .modified
        } else if wasMoved {
            rowStatus = .moved
        } else {
            rowStatus = .unchanged
        }

        return SpreadsheetRowDiff(
            id: id,
            oldRowNumber: oldRowIndex.map { $0 + 1 },
            newRowNumber: newRowIndex.map { $0 + 1 },
            primaryKeyValue: keyValue,
            status: rowStatus,
            cells: cells
        )
    }

    public static func compareSingleCell(id: Int, old: SpreadsheetCell, new: SpreadsheetCell) -> SpreadsheetCellDiff {
        let valueSame = (old.value == new.value)
        let normOldFormula = normalizeFormulaForComparison(old.formula)
        let normNewFormula = normalizeFormulaForComparison(new.formula)
        let formulaSame = (normOldFormula == normNewFormula)

        if valueSame && formulaSame {
            return SpreadsheetCellDiff(
                id: id,
                oldCell: old,
                newCell: new,
                kind: .unchanged,
                valueSegments: new.value.isEmpty ? [] : [DiffSegment(id: 0, kind: .equal, text: new.value)]
            )
        }

        let kind: SpreadsheetCellChangeKind
        if normOldFormula == nil && normNewFormula == nil {
            kind = .valueChanged
        } else if !formulaSame && !valueSame {
            kind = .formulaAndValueChanged
        } else if !formulaSame && valueSame {
            kind = .formulaOnlyChanged
        } else {
            // 公式未变（且非空），但显示计算值发生了更新
            kind = .formulaRecalculated
        }

        return SpreadsheetCellDiff(
            id: id,
            oldCell: old,
            newCell: new,
            kind: kind,
            valueSegments: TextDiff.inlineDiff(old: old.value, new: new.value)
        )
    }

    private static func normalizeFormulaForComparison(_ formula: String?) -> String? {
        guard let f = formula?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else {
            return nil
        }
        return f.hasPrefix("=") ? f : "=\(f)"
    }

    // MARK: - Single-Side Sheet (Whole Sheet Added or Deleted)

    private static func makeSingleSideSheetDiff(
        name: String,
        sheet: SpreadsheetSheet,
        isAdded: Bool,
        mode: SpreadsheetAlignmentMode
    ) -> SpreadsheetSheetDiff {
        let headerIdx = detectHeaderRowIndex(in: sheet.rows)
        let candidates = extractCandidateColumns(from: sheet.rows, headerRow: headerIdx)
        let colCount = sheet.columnCount
        let cols: [AlignedSpreadsheetColumn] = (0..<colCount).map { c in
            let letter = SpreadsheetParser.columnIndexToLetters(c)
            let title = (headerIdx != nil && headerIdx! < sheet.rows.count && c < sheet.rows[headerIdx!].count)
                ? sheet.rows[headerIdx!][c].value
                : ""
            return AlignedSpreadsheetColumn(
                id: c,
                oldColIndex: isAdded ? nil : c,
                newColIndex: isAdded ? c : nil,
                columnLetter: letter,
                headerTitle: title,
                status: isAdded ? .added : .deleted,
                isPrimaryKey: false
            )
        }

        var formulaChanges = 0
        let rows: [SpreadsheetRowDiff] = sheet.rows.enumerated().map { rIdx, rCells in
            let isHeader = (rIdx == headerIdx)
            let cDiffs: [SpreadsheetCellDiff] = rCells.enumerated().map { cIdx, cell in
                if cell.formula != nil { formulaChanges += 1 }
                let kind: SpreadsheetCellChangeKind = cell.isEmpty ? .unchanged : (isAdded ? .added : .deleted)
                let segKind: DiffKind = isAdded ? .insert : .delete
                return SpreadsheetCellDiff(
                    id: cIdx,
                    oldCell: isAdded ? .empty : cell,
                    newCell: isAdded ? cell : .empty,
                    kind: kind,
                    valueSegments: cell.value.isEmpty ? [] : [DiffSegment(id: 0, kind: segKind, text: cell.value)]
                )
            }
            return SpreadsheetRowDiff(
                id: rIdx,
                oldRowNumber: isAdded ? nil : rIdx + 1,
                newRowNumber: isAdded ? rIdx + 1 : nil,
                primaryKeyValue: nil,
                status: isHeader ? .header : (isAdded ? .added : .deleted),
                cells: cDiffs
            )
        }

        let dataCount = max(0, sheet.rows.count - (headerIdx != nil ? 1 : 0))
        return SpreadsheetSheetDiff(
            name: name,
            sheetStatus: isAdded ? .added : .deleted,
            appliedMode: mode,
            effectiveKeyNewCol: nil,
            alignmentSummary: isAdded ? "整张工作表为新增状态" : "整张工作表已被删除",
            candidateColumns: candidates,
            columns: cols,
            rows: rows,
            addedRowCount: isAdded ? dataCount : 0,
            deletedRowCount: isAdded ? 0 : dataCount,
            modifiedRowCount: 0,
            movedRowCount: 0,
            formulaChangeCount: formulaChanges,
            recalculatedCount: 0
        )
    }
}
