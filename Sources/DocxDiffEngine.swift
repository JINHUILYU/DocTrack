import Foundation

public enum WordTableRowChangeKind: Equatable, Sendable {
    case unchanged
    case added
    case deleted
    case modified
}

public struct WordTableCellDiff: Equatable, Sendable, Identifiable {
    public let id: Int
    public let oldText: String
    public let newText: String
    public let isChanged: Bool
    public let segments: [DiffSegment]
}

public struct WordTableRowDiff: Equatable, Sendable, Identifiable {
    public let id: Int
    public let oldRowNumber: Int?
    public let newRowNumber: Int?
    public let kind: WordTableRowChangeKind
    public let cells: [WordTableCellDiff]
}

public struct WordTableDiff: Equatable, Sendable {
    public let oldTableIndex: Int?
    public let newTableIndex: Int?
    public let columnCount: Int
    public let rows: [WordTableRowDiff]
    public let addedRowCount: Int
    public let deletedRowCount: Int
    public let modifiedRowCount: Int

    public var hasChanges: Bool {
        addedRowCount > 0 || deletedRowCount > 0 || modifiedRowCount > 0
    }
}

public enum WordBlockDiffKind: Equatable, Sendable {
    case unchangedParagraph(WordParagraph)
    case addedParagraph(WordParagraph)
    case deletedParagraph(WordParagraph)
    case modifiedParagraph(
        old: WordParagraph,
        new: WordParagraph,
        segments: [DiffSegment],
        styleChanged: Bool,
        imagesChanged: Bool
    )
    case unchangedTable(WordTable)
    case addedTable(WordTable)
    case deletedTable(WordTable)
    case modifiedTable(WordTableDiff)

    public var isChanged: Bool {
        switch self {
        case .unchangedParagraph, .unchangedTable:
            return false
        default:
            return true
        }
    }
}

public struct WordBlockDiffItem: Equatable, Sendable, Identifiable {
    public let id: Int
    /// 所在章节标题上下文（例如 `2.1 监控通道通信接口`），便于“仅看变更”模式下快速定位章节
    public let sectionContext: String?
    public let kind: WordBlockDiffKind
}

public enum WordCommentChangeKind: Equatable, Sendable {
    case added(WordComment)
    case deleted(WordComment)
    case modified(old: WordComment, new: WordComment, segments: [DiffSegment])
}

public struct WordCommentDiffItem: Equatable, Sendable, Identifiable {
    public let id: Int
    public let kind: WordCommentChangeKind
}

public struct WordDocumentDiff: Equatable, Sendable {
    public let items: [WordBlockDiffItem]
    public let commentDiffs: [WordCommentDiffItem]
    public let headerChanges: [DiffSegment]?
    public let footerChanges: [DiffSegment]?
    public let addedCount: Int
    public let modifiedCount: Int
    public let deletedCount: Int

    public var totalChanges: Int {
        addedCount + modifiedCount + deletedCount + commentDiffs.count
            + (headerChanges != nil ? 1 : 0)
            + (footerChanges != nil ? 1 : 0)
    }

    public var isIdentical: Bool {
        totalChanges == 0
    }
}

/// Word (.docx) 块级、段落字符级、内嵌表格行列级与批注语义对比引擎
public enum DocxDiffEngine {

    public static func compare(old oldDoc: WordDocument, new newDoc: WordDocument) -> WordDocumentDiff {
        let rawEdits = TextDiff.diffElements(oldDoc.blocks, newDoc.blocks)

        // 将相邻的 delete 与 insert 聚合成局部替换块（Hunk），进一步做段落相似度配对与表格结构对比
        enum Chunk {
            case equal(WordBlock)
            case hunk(deleted: [WordBlock], inserted: [WordBlock])
        }

        var chunks: [Chunk] = []
        var pendingDeletes: [WordBlock] = []
        var pendingInserts: [WordBlock] = []

        func flushHunk() {
            if !pendingDeletes.isEmpty || !pendingInserts.isEmpty {
                chunks.append(.hunk(deleted: pendingDeletes, inserted: pendingInserts))
                pendingDeletes.removeAll()
                pendingInserts.removeAll()
            }
        }

        for edit in rawEdits {
            switch edit {
            case .equal(_, _, let blk):
                flushHunk()
                chunks.append(.equal(blk))
            case .delete(_, let blk):
                pendingDeletes.append(blk)
            case .insert(_, let blk):
                pendingInserts.append(blk)
            }
        }
        flushHunk()

        var diffKinds: [WordBlockDiffKind] = []
        var addedCount = 0
        var modifiedCount = 0
        var deletedCount = 0

        for chunk in chunks {
            switch chunk {
            case .equal(let blk):
                switch blk {
                case .paragraph(let p):
                    diffKinds.append(.unchangedParagraph(p))
                case .table(let t):
                    diffKinds.append(.unchangedTable(t))
                }
            case .hunk(let delBlocks, let insBlocks):
                let paired = pairHunkBlocks(deleted: delBlocks, inserted: insBlocks)
                for kind in paired {
                    switch kind {
                    case .addedParagraph, .addedTable:
                        addedCount += 1
                    case .deletedParagraph, .deletedTable:
                        deletedCount += 1
                    case .modifiedParagraph, .modifiedTable:
                        modifiedCount += 1
                    case .unchangedParagraph, .unchangedTable:
                        break
                    }
                    diffKinds.append(kind)
                }
            }
        }

        // 标注每个块所属的最近章节标题路径
        var activeHeadings: [Int: String] = [:]
        var items: [WordBlockDiffItem] = []
        items.reserveCapacity(diffKinds.count)

        for (idx, kind) in diffKinds.enumerated() {
            let currentContext = formatHeadingBreadcrumb(activeHeadings)
            if let (lvl, title) = extractHeading(from: kind) {
                activeHeadings[lvl] = title
                for deeper in activeHeadings.keys where deeper > lvl {
                    activeHeadings.removeValue(forKey: deeper)
                }
            }
            items.append(WordBlockDiffItem(
                id: idx,
                sectionContext: currentContext,
                kind: kind
            ))
        }

        let commentDiffs = diffComments(old: oldDoc.comments, new: newDoc.comments)

        let oldHeaderText = oldDoc.headers.joined(separator: "\n")
        let newHeaderText = newDoc.headers.joined(separator: "\n")
        let headerChanges = (oldHeaderText != newHeaderText)
            ? TextDiff.inlineDiff(old: oldHeaderText, new: newHeaderText)
            : nil

        let oldFooterText = oldDoc.footers.joined(separator: "\n")
        let newFooterText = newDoc.footers.joined(separator: "\n")
        let footerChanges = (oldFooterText != newFooterText)
            ? TextDiff.inlineDiff(old: oldFooterText, new: newFooterText)
            : nil

        return WordDocumentDiff(
            items: items,
            commentDiffs: commentDiffs,
            headerChanges: headerChanges,
            footerChanges: footerChanges,
            addedCount: addedCount,
            modifiedCount: modifiedCount,
            deletedCount: deletedCount
        )
    }

    // MARK: - Hunk Block Pairing

    private static func pairHunkBlocks(deleted: [WordBlock], inserted: [WordBlock]) -> [WordBlockDiffKind] {
        if deleted.isEmpty {
            return inserted.map { blk in
                switch blk {
                case .paragraph(let p): return .addedParagraph(p)
                case .table(let t): return .addedTable(t)
                }
            }
        }
        if inserted.isEmpty {
            return deleted.map { blk in
                switch blk {
                case .paragraph(let p): return .deletedParagraph(p)
                case .table(let t): return .deletedTable(t)
                }
            }
        }

        // 在单调顺序约束下寻找高相似度配对（保持阅读顺序不交叉乱序）
        var matchedPairs: [(dIdx: Int, iIdx: Int)] = []
        var searchStartJ = 0

        for (i, dBlk) in deleted.enumerated() {
            var bestJ: Int?
            var bestScore = 0.0

            let windowEnd = min(inserted.count, searchStartJ + 24)
            guard searchStartJ < windowEnd else { continue }

            for j in searchStartJ..<windowEnd {
                let score = blockSimilarity(dBlk, inserted[j])
                if score > bestScore {
                    bestScore = score
                    bestJ = j
                }
            }

            if let j = bestJ, bestScore >= 0.30 {
                matchedPairs.append((dIdx: i, iIdx: j))
                searchStartJ = j + 1
            }
        }

        // 若单元素 1 对 1 同类型替换（例如单段改写或单张表改写），即使相似度较低也优先做修改对比
        if matchedPairs.isEmpty && deleted.count == 1 && inserted.count == 1 {
            switch (deleted[0], inserted[0]) {
            case (.paragraph(let p1), .paragraph(let p2)) where (!p1.text.isEmpty && !p2.text.isEmpty && TextDiff.similarity(p1.text, p2.text) >= 0.15) || (!p1.images.isEmpty && !p2.images.isEmpty):
                matchedPairs = [(0, 0)]
            case (.table, .table):
                matchedPairs = [(0, 0)]
            default:
                break
            }
        }

        var output: [WordBlockDiffKind] = []
        var curD = 0
        var curI = 0

        for pair in matchedPairs {
            while curD < pair.dIdx {
                output.append(asDeleted(deleted[curD]))
                curD += 1
            }
            while curI < pair.iIdx {
                output.append(asAdded(inserted[curI]))
                curI += 1
            }

            switch (deleted[pair.dIdx], inserted[pair.iIdx]) {
            case (.paragraph(let oldP), .paragraph(let newP)):
                let segs = TextDiff.inlineDiff(old: oldP.text, new: newP.text)
                let styleChanged = (oldP.headingLevel != newP.headingLevel) || (oldP.styleName != newP.styleName)
                let imagesChanged = (oldP.images != newP.images)
                output.append(.modifiedParagraph(
                    old: oldP,
                    new: newP,
                    segments: segs,
                    styleChanged: styleChanged,
                    imagesChanged: imagesChanged
                ))
            case (.table(let oldT), .table(let newT)):
                let tblDiff = diffWordTable(old: oldT, new: newT)
                output.append(.modifiedTable(tblDiff))
            default:
                output.append(asDeleted(deleted[pair.dIdx]))
                output.append(asAdded(inserted[pair.iIdx]))
            }

            curD = pair.dIdx + 1
            curI = pair.iIdx + 1
        }

        while curD < deleted.count {
            output.append(asDeleted(deleted[curD]))
            curD += 1
        }
        while curI < inserted.count {
            output.append(asAdded(inserted[curI]))
            curI += 1
        }

        return output
    }

    private static func blockSimilarity(_ a: WordBlock, _ b: WordBlock) -> Double {
        switch (a, b) {
        case (.paragraph(let p1), .paragraph(let p2)):
            if p1.text.isEmpty && p2.text.isEmpty {
                return (!p1.images.isEmpty && !p2.images.isEmpty) ? 0.6 : 0.0
            }
            var score = TextDiff.similarity(p1.text, p2.text)
            if let h1 = p1.headingLevel, let h2 = p2.headingLevel, h1 != h2 {
                score *= 0.7
            }
            return score
        case (.table(let t1), .table(let t2)):
            let header1 = t1.rows.first?.joined(separator: "|") ?? ""
            let header2 = t2.rows.first?.joined(separator: "|") ?? ""
            let hSim = TextDiff.similarity(header1, header2)
            let colRatio = (max(t1.columnCount, t2.columnCount) > 0)
                ? Double(min(t1.columnCount, t2.columnCount)) / Double(max(t1.columnCount, t2.columnCount))
                : 0.0
            return hSim * 0.7 + colRatio * 0.3
        default:
            return 0.0
        }
    }

    private static func asDeleted(_ block: WordBlock) -> WordBlockDiffKind {
        switch block {
        case .paragraph(let p): return .deletedParagraph(p)
        case .table(let t): return .deletedTable(t)
        }
    }

    private static func asAdded(_ block: WordBlock) -> WordBlockDiffKind {
        switch block {
        case .paragraph(let p): return .addedParagraph(p)
        case .table(let t): return .addedTable(t)
        }
    }

    // MARK: - Word Table 2D Diff

    public static func diffWordTable(old: WordTable, new: WordTable) -> WordTableDiff {
        let maxCols = max(old.columnCount, new.columnCount)
        let normOld = old.rows.map { padRow($0, to: maxCols) }
        let normNew = new.rows.map { padRow($0, to: maxCols) }

        let rowEdits = TextDiff.diffElements(normOld, normNew)
        var outRows: [WordTableRowDiff] = []
        var addedRows = 0
        var deletedRows = 0
        var modifiedRows = 0

        var pendingDel: [(idx: Int, cells: [String])] = []
        var pendingIns: [(idx: Int, cells: [String])] = []

        func flushTableHunk() {
            guard !pendingDel.isEmpty || !pendingIns.isEmpty else { return }
            var startJ = 0
            var pairs: [(Int, Int)] = []

            for (i, dRow) in pendingDel.enumerated() {
                var bestJ: Int?
                var bestScore = 0.0
                for j in startJ..<min(pendingIns.count, startJ + 16) {
                    let iRow = pendingIns[j]
                    // 首列（常为字段名或编号）相同给予高权重
                    let firstColMatch = (!dRow.cells.isEmpty && !iRow.cells.isEmpty && !dRow.cells[0].isEmpty && dRow.cells[0] == iRow.cells[0])
                    let sim = TextDiff.similarity(dRow.cells.joined(separator: "\t"), iRow.cells.joined(separator: "\t"))
                    let score = firstColMatch ? max(sim, 0.65) : sim
                    if score > bestScore {
                        bestScore = score
                        bestJ = j
                    }
                }
                if let j = bestJ, bestScore >= 0.32 {
                    pairs.append((i, j))
                    startJ = j + 1
                }
            }

            if pairs.isEmpty && pendingDel.count == 1 && pendingIns.count == 1 {
                pairs = [(0, 0)]
            }

            var cd = 0
            var ci = 0
            for (pi, pj) in pairs {
                while cd < pi {
                    let row = pendingDel[cd]
                    deletedRows += 1
                    outRows.append(makeSingleSideTableRow(id: outRows.count, oldNum: row.idx + 1, newNum: nil, kind: .deleted, cells: row.cells))
                    cd += 1
                }
                while ci < pj {
                    let row = pendingIns[ci]
                    addedRows += 1
                    outRows.append(makeSingleSideTableRow(id: outRows.count, oldNum: nil, newNum: row.idx + 1, kind: .added, cells: row.cells))
                    ci += 1
                }

                let dRow = pendingDel[pi]
                let iRow = pendingIns[pj]
                modifiedRows += 1
                let cellDiffs: [WordTableCellDiff] = (0..<maxCols).map { c in
                    let ov = dRow.cells[c]
                    let nv = iRow.cells[c]
                    return WordTableCellDiff(
                        id: c,
                        oldText: ov,
                        newText: nv,
                        isChanged: ov != nv,
                        segments: TextDiff.inlineDiff(old: ov, new: nv)
                    )
                }
                outRows.append(WordTableRowDiff(
                    id: outRows.count,
                    oldRowNumber: dRow.idx + 1,
                    newRowNumber: iRow.idx + 1,
                    kind: .modified,
                    cells: cellDiffs
                ))
                cd = pi + 1
                ci = pj + 1
            }

            while cd < pendingDel.count {
                let row = pendingDel[cd]
                deletedRows += 1
                outRows.append(makeSingleSideTableRow(id: outRows.count, oldNum: row.idx + 1, newNum: nil, kind: .deleted, cells: row.cells))
                cd += 1
            }
            while ci < pendingIns.count {
                let row = pendingIns[ci]
                addedRows += 1
                outRows.append(makeSingleSideTableRow(id: outRows.count, oldNum: nil, newNum: row.idx + 1, kind: .added, cells: row.cells))
                ci += 1
            }

            pendingDel.removeAll()
            pendingIns.removeAll()
        }

        for edit in rowEdits {
            switch edit {
            case .equal(let oIdx, let nIdx, let cells):
                flushTableHunk()
                let cellDiffs = cells.enumerated().map { c, txt in
                    WordTableCellDiff(
                        id: c,
                        oldText: txt,
                        newText: txt,
                        isChanged: false,
                        segments: txt.isEmpty ? [] : [DiffSegment(id: 0, kind: .equal, text: txt)]
                    )
                }
                outRows.append(WordTableRowDiff(
                    id: outRows.count,
                    oldRowNumber: oIdx + 1,
                    newRowNumber: nIdx + 1,
                    kind: .unchanged,
                    cells: cellDiffs
                ))
            case .delete(let oIdx, let cells):
                pendingDel.append((idx: oIdx, cells: cells))
            case .insert(let nIdx, let cells):
                pendingIns.append((idx: nIdx, cells: cells))
            }
        }
        flushTableHunk()

        return WordTableDiff(
            oldTableIndex: old.index,
            newTableIndex: new.index,
            columnCount: maxCols,
            rows: outRows,
            addedRowCount: addedRows,
            deletedRowCount: deletedRows,
            modifiedRowCount: modifiedRows
        )
    }

    private static func makeSingleSideTableRow(
        id: Int,
        oldNum: Int?,
        newNum: Int?,
        kind: WordTableRowChangeKind,
        cells: [String]
    ) -> WordTableRowDiff {
        let segKind: DiffKind = (kind == .added) ? .insert : .delete
        let cellDiffs = cells.enumerated().map { idx, txt in
            WordTableCellDiff(
                id: idx,
                oldText: kind == .deleted ? txt : "",
                newText: kind == .added ? txt : "",
                isChanged: true,
                segments: txt.isEmpty ? [] : [DiffSegment(id: 0, kind: segKind, text: txt)]
            )
        }
        return WordTableRowDiff(
            id: id,
            oldRowNumber: oldNum,
            newRowNumber: newNum,
            kind: kind,
            cells: cellDiffs
        )
    }

    private static func padRow(_ row: [String], to count: Int) -> [String] {
        if row.count >= count { return row }
        return row + Array(repeating: "", count: count - row.count)
    }

    // MARK: - Section Context & Comments

    private static func extractHeading(from kind: WordBlockDiffKind) -> (Int, String)? {
        let para: WordParagraph?
        switch kind {
        case .unchangedParagraph(let p), .addedParagraph(let p):
            para = p
        case .modifiedParagraph(_, let newP, _, _, _):
            para = newP
        default:
            para = nil
        }
        guard let p = para, let lvl = p.headingLevel else { return nil }
        let clean = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return (lvl, clean)
    }

    private static func formatHeadingBreadcrumb(_ map: [Int: String]) -> String? {
        guard !map.isEmpty else { return nil }
        let parts = map.keys.sorted().compactMap { map[$0] }
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }

    private static func diffComments(old: [WordComment], new: [WordComment]) -> [WordCommentDiffItem] {
        var oldById: [String: WordComment] = [:]
        for c in old { oldById[c.id] = c }
        var newById: [String: WordComment] = [:]
        for c in new { newById[c.id] = c }

        var results: [WordCommentDiffItem] = []
        var visitedIds = Set<String>()

        for nc in new {
            visitedIds.insert(nc.id)
            if let oc = oldById[nc.id] {
                if oc.text != nc.text || oc.author != nc.author {
                    results.append(WordCommentDiffItem(
                        id: results.count,
                        kind: .modified(old: oc, new: nc, segments: TextDiff.inlineDiff(old: oc.text, new: nc.text))
                    ))
                }
            } else {
                results.append(WordCommentDiffItem(id: results.count, kind: .added(nc)))
            }
        }

        for oc in old where !visitedIds.contains(oc.id) && newById[oc.id] == nil {
            results.append(WordCommentDiffItem(id: results.count, kind: .deleted(oc)))
        }

        return results
    }
}
