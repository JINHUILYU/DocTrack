import Foundation

public struct WordImageRef: Equatable, Hashable, Sendable {
    public let relId: String
    public let targetPath: String
    public let fileName: String
    public let byteSize: Int
    public let sha256Short: String

    public var summaryLabel: String {
        let kb = max(1, (byteSize + 512) / 1024)
        return "\(fileName) (\(kb) KB · #\(sha256Short))"
    }
}

public struct WordComment: Equatable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let date: String
    public let text: String
}

public struct WordParagraph: Equatable, Sendable {
    public let text: String
    public let styleId: String?
    public let styleName: String?
    public let headingLevel: Int?
    public let listLevel: Int?
    public let images: [WordImageRef]
    public let commentIds: [String]

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty
    }
}

public struct WordTable: Equatable, Sendable {
    public let index: Int
    public let rows: [[String]]

    public var columnCount: Int {
        rows.map(\.count).max() ?? 0
    }
}

public enum WordBlock: Equatable, Sendable {
    case paragraph(WordParagraph)
    case table(WordTable)
}

public struct WordDocument: Equatable, Sendable {
    public let blocks: [WordBlock]
    public let comments: [WordComment]
    public let headers: [String]
    public let footers: [String]

    public static let empty = WordDocument(blocks: [], comments: [], headers: [], footers: [])

    public var paragraphCount: Int {
        blocks.reduce(0) { acc, block in
            if case .paragraph(let p) = block, !p.isEmpty { return acc + 1 }
            return acc
        }
    }

    public var tableCount: Int {
        blocks.reduce(0) { acc, block in
            if case .table = block { return acc + 1 }
            return acc
        }
    }
}

/// OOXML Word (.docx) 结构化语义解析器
public enum DocxParser {
    private struct StyleMeta {
        let name: String
        let headingLevel: Int?
    }

    public static func parse(data: Data) throws -> WordDocument {
        if data.isEmpty {
            return .empty
        }
        let archive = try ZipArchive(data: data)
        guard let docXMLData = archive.extractOptionalData(path: "word/document.xml") else {
            throw ZipError.entryNotFound("word/document.xml")
        }

        let stylesMap = parseStyles(archive: archive)
        let relsMap = parseRelationships(archive: archive, relsPath: "word/_rels/document.xml.rels")
        let comments = parseComments(archive: archive)

        let xmlDoc = try XMLHelpers.parseDocument(data: docXMLData)
        guard let root = xmlDoc.rootElement() else {
            return .empty
        }
        let body = root.firstChild(named: "body") ?? root

        var blocks: [WordBlock] = []
        var tableCounter = 0
        collectBodyBlocks(
            from: body,
            stylesMap: stylesMap,
            relsMap: relsMap,
            archive: archive,
            tableCounter: &tableCounter,
            into: &blocks
        )

        let (headers, footers) = parseHeadersAndFooters(archive: archive, relsMap: relsMap)
        return WordDocument(
            blocks: blocks,
            comments: comments,
            headers: headers,
            footers: footers
        )
    }

    // MARK: - Body Block Traversal

    private static func collectBodyBlocks(
        from container: XMLElement,
        stylesMap: [String: StyleMeta],
        relsMap: [String: (type: String, target: String)],
        archive: ZipArchive,
        tableCounter: inout Int,
        into blocks: inout [WordBlock]
    ) {
        for child in container.childElements {
            switch child.ooxmlLocalName {
            case "p":
                let para = parseParagraph(
                    child,
                    stylesMap: stylesMap,
                    relsMap: relsMap,
                    archive: archive
                )
                if !para.isEmpty {
                    blocks.append(.paragraph(para))
                }
            case "tbl":
                tableCounter += 1
                let tbl = parseTable(
                    child,
                    index: tableCounter,
                    stylesMap: stylesMap,
                    relsMap: relsMap,
                    archive: archive
                )
                if !tbl.rows.isEmpty {
                    blocks.append(.table(tbl))
                }
            case "sdt":
                // 递归进入结构化文档标签（如目录、内容控件）
                if let sdtContent = child.firstChild(named: "sdtContent") {
                    collectBodyBlocks(
                        from: sdtContent,
                        stylesMap: stylesMap,
                        relsMap: relsMap,
                        archive: archive,
                        tableCounter: &tableCounter,
                        into: &blocks
                    )
                }
            default:
                break
            }
        }
    }

    // MARK: - Paragraph Parsing

    private static func parseParagraph(
        _ pElem: XMLElement,
        stylesMap: [String: StyleMeta],
        relsMap: [String: (type: String, target: String)],
        archive: ZipArchive
    ) -> WordParagraph {
        var styleId: String?
        var styleName: String?
        var headingLevel: Int?
        var listLevel: Int?

        if let pPr = pElem.firstChild(named: "pPr") {
            if let pStyle = pPr.firstChild(named: "pStyle")?.attr("val") {
                styleId = pStyle
                if let meta = stylesMap[pStyle] {
                    styleName = meta.name
                    headingLevel = meta.headingLevel
                } else {
                    headingLevel = inferHeadingLevel(from: pStyle)
                }
            }
            if let directOutline = pPr.firstChild(named: "outlineLvl")?.attr("val"),
               let lvl = Int(directOutline), (0...8).contains(lvl) {
                headingLevel = min(lvl + 1, 6)
            }
            if let numPr = pPr.firstChild(named: "numPr") {
                let numId = numPr.firstChild(named: "numId")?.attr("val") ?? "0"
                if numId != "0" {
                    let ilvl = Int(numPr.firstChild(named: "ilvl")?.attr("val") ?? "0") ?? 0
                    listLevel = ilvl
                }
            }
        }

        var textBuffer = ""
        var images: [WordImageRef] = []
        var commentIds: [String] = []

        extractInlineParagraphContent(
            from: pElem,
            relsMap: relsMap,
            archive: archive,
            text: &textBuffer,
            images: &images,
            commentIds: &commentIds
        )

        // 去重 commentIds 保持顺序
        var uniqueComments: [String] = []
        for cid in commentIds where !uniqueComments.contains(cid) {
            uniqueComments.append(cid)
        }

        return WordParagraph(
            text: textBuffer.trimmingCharacters(in: CharacterSet(charactersIn: "\r")),
            styleId: styleId,
            styleName: styleName,
            headingLevel: headingLevel,
            listLevel: listLevel,
            images: images,
            commentIds: uniqueComments
        )
    }

    private static func extractInlineParagraphContent(
        from element: XMLElement,
        relsMap: [String: (type: String, target: String)],
        archive: ZipArchive,
        text: inout String,
        images: inout [WordImageRef],
        commentIds: inout [String]
    ) {
        for child in element.childElements {
            let tag = child.ooxmlLocalName
            switch tag {
            case "pPr", "rPr", "del", "instrText", "proofErr", "Fallback":
                // 跳过属性、修订已删除节点 <w:del>、域代码指令 <w:instrText> 及兼容回退分支
                continue
            case "t":
                if let val = child.stringValue {
                    text.append(val)
                }
            case "tab":
                text.append("\t")
            case "br", "cr":
                text.append("\n")
            case "noBreakHyphen":
                text.append("-")
            case "commentRangeStart", "commentReference":
                if let cid = child.attr("id") {
                    commentIds.append(cid)
                }
            case "blip", "imagedata":
                if let rId = child.attr("embed") ?? child.attr("id") {
                    if let ref = resolveImageRef(rId: rId, relsMap: relsMap, archive: archive) {
                        images.append(ref)
                    }
                }
            default:
                extractInlineParagraphContent(
                    from: child,
                    relsMap: relsMap,
                    archive: archive,
                    text: &text,
                    images: &images,
                    commentIds: &commentIds
                )
            }
        }
    }

    private static func resolveImageRef(
        rId: String,
        relsMap: [String: (type: String, target: String)],
        archive: ZipArchive
    ) -> WordImageRef? {
        guard let rel = relsMap[rId] else { return nil }
        let target = rel.target
        let fullPath: String
        if target.hasPrefix("/") {
            fullPath = ZipArchive.normalizePath(target)
        } else {
            fullPath = ZipArchive.normalizePath("word/\(target)")
        }
        let fileName = (fullPath as NSString).lastPathComponent
        if let imgData = archive.extractOptionalData(path: fullPath) {
            return WordImageRef(
                relId: rId,
                targetPath: fullPath,
                fileName: fileName,
                byteSize: imgData.count,
                sha256Short: XMLHelpers.shortSHA256(imgData)
            )
        } else {
            return WordImageRef(
                relId: rId,
                targetPath: fullPath,
                fileName: fileName,
                byteSize: 0,
                sha256Short: "external"
            )
        }
    }

    // MARK: - Table Parsing (with gridSpan & vMerge awareness)

    private static func parseTable(
        _ tblElem: XMLElement,
        index: Int,
        stylesMap: [String: StyleMeta],
        relsMap: [String: (type: String, target: String)],
        archive: ZipArchive
    ) -> WordTable {
        var matrix: [[String]] = []
        var prevRowValues: [String] = []

        for tr in tblElem.children(named: "tr") {
            var currentRow: [String] = []
            let cells = gatherRowCells(from: tr)

            for tc in cells {
                let tcPr = tc.firstChild(named: "tcPr")
                let gridSpan = max(1, Int(tcPr?.firstChild(named: "gridSpan")?.attr("val") ?? "1") ?? 1)
                let vMergeElem = tcPr?.firstChild(named: "vMerge")
                let isVMergeContinue: Bool
                if let vm = vMergeElem {
                    let val = vm.attr("val")?.lowercased()
                    isVMergeContinue = (val == nil || val == "continue")
                } else {
                    isVMergeContinue = false
                }

                var cellLines: [String] = []
                for p in gatherCellParagraphs(from: tc) {
                    let parsed = parseParagraph(p, stylesMap: stylesMap, relsMap: relsMap, archive: archive)
                    var piece = parsed.text
                    if !parsed.images.isEmpty {
                        let imgTag = parsed.images.map { "[图片:\($0.fileName)#\($0.sha256Short)]" }.joined(separator: " ")
                        piece = piece.isEmpty ? imgTag : "\(piece) \(imgTag)"
                    }
                    let trimmed = piece.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
                    if !trimmed.isEmpty {
                        cellLines.append(trimmed)
                    }
                }
                var cellText = cellLines.joined(separator: "\n")

                let colIdx = currentRow.count
                if isVMergeContinue && cellText.isEmpty && colIdx < prevRowValues.count {
                    // 纵向合并延续单元格标记，避免丢失合并语义
                    cellText = "↑"
                }

                currentRow.append(cellText)
                if gridSpan > 1 {
                    for _ in 1..<gridSpan {
                        currentRow.append("←")
                    }
                }
            }
            if !currentRow.isEmpty {
                matrix.append(currentRow)
                prevRowValues = currentRow
            }
        }

        // 对齐所有行的列宽
        let maxCols = matrix.map(\.count).max() ?? 0
        if maxCols > 0 {
            for r in 0..<matrix.count where matrix[r].count < maxCols {
                matrix[r].append(contentsOf: Array(repeating: "", count: maxCols - matrix[r].count))
            }
        }

        return WordTable(index: index, rows: matrix)
    }

    private static func gatherRowCells(from element: XMLElement) -> [XMLElement] {
        var result: [XMLElement] = []
        for child in element.childElements {
            if child.ooxmlLocalName == "tc" {
                result.append(child)
            } else if child.ooxmlLocalName == "sdt", let content = child.firstChild(named: "sdtContent") {
                result.append(contentsOf: gatherRowCells(from: content))
            }
        }
        return result
    }

    private static func gatherCellParagraphs(from tc: XMLElement) -> [XMLElement] {
        var result: [XMLElement] = []
        for child in tc.childElements {
            switch child.ooxmlLocalName {
            case "p":
                result.append(child)
            case "sdt":
                if let content = child.firstChild(named: "sdtContent") {
                    result.append(contentsOf: gatherCellParagraphs(from: content))
                }
            case "tbl":
                // 单元格内嵌套子表：提取其内部段落避免遗漏
                for tr in child.children(named: "tr") {
                    for subTc in gatherRowCells(from: tr) {
                        result.append(contentsOf: gatherCellParagraphs(from: subTc))
                    }
                }
            default:
                break
            }
        }
        return result
    }

    // MARK: - Styles, Relationships, Comments, Headers/Footers

    private static func parseStyles(archive: ZipArchive) -> [String: StyleMeta] {
        guard let data = archive.extractOptionalData(path: "word/styles.xml"),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return [:]
        }
        var map: [String: StyleMeta] = [:]
        for style in root.children(named: "style") {
            guard let styleId = style.attr("styleId") else { continue }
            let name = style.firstChild(named: "name")?.attr("val") ?? styleId
            var headingLevel = inferHeadingLevel(from: name) ?? inferHeadingLevel(from: styleId)
            if let pPr = style.firstChild(named: "pPr"),
               let outlineVal = pPr.firstChild(named: "outlineLvl")?.attr("val"),
               let lvl = Int(outlineVal), (0...8).contains(lvl) {
                headingLevel = min(lvl + 1, 6)
            }
            map[styleId] = StyleMeta(name: name, headingLevel: headingLevel)
        }
        return map
    }

    private static func inferHeadingLevel(from raw: String) -> Int? {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let prefixes = ["heading ", "heading", "标题 ", "标题"]
        for prefix in prefixes where lower.hasPrefix(prefix) {
            let tail = lower.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if let lvl = Int(tail), (1...6).contains(lvl) {
                return lvl
            }
        }
        return nil
    }

    private static func parseRelationships(
        archive: ZipArchive,
        relsPath: String
    ) -> [String: (type: String, target: String)] {
        guard let data = archive.extractOptionalData(path: relsPath),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return [:]
        }
        var map: [String: (type: String, target: String)] = [:]
        for rel in root.children(named: "Relationship") {
            guard let id = rel.attr("Id"),
                  let target = rel.attr("Target") else { continue }
            let type = rel.attr("Type") ?? ""
            map[id] = (type, target)
        }
        return map
    }

    private static func parseComments(archive: ZipArchive) -> [WordComment] {
        guard let data = archive.extractOptionalData(path: "word/comments.xml"),
              let doc = try? XMLHelpers.parseDocument(data: data),
              let root = doc.rootElement() else {
            return []
        }
        var list: [WordComment] = []
        for c in root.children(named: "comment") {
            let id = c.attr("id") ?? ""
            let author = c.attr("author") ?? "未知作者"
            let date = c.attr("date") ?? ""
            var lines: [String] = []
            for p in c.children(named: "p") {
                var buf = ""
                var imgs: [WordImageRef] = []
                var cids: [String] = []
                extractInlineParagraphContent(
                    from: p,
                    relsMap: [:],
                    archive: archive,
                    text: &buf,
                    images: &imgs,
                    commentIds: &cids
                )
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
            list.append(WordComment(
                id: id,
                author: author,
                date: date,
                text: lines.joined(separator: "\n")
            ))
        }
        return list
    }

    private static func parseHeadersAndFooters(
        archive: ZipArchive,
        relsMap: [String: (type: String, target: String)]
    ) -> (headers: [String], footers: [String]) {
        var headers: [String] = []
        var footers: [String] = []

        let sortedRels = relsMap.sorted { $0.key < $1.key }
        for (_, rel) in sortedRels {
            let isHeader = rel.type.hasSuffix("/header")
            let isFooter = rel.type.hasSuffix("/footer")
            guard isHeader || isFooter else { continue }

            let fullPath = rel.target.hasPrefix("/")
                ? ZipArchive.normalizePath(rel.target)
                : ZipArchive.normalizePath("word/\(rel.target)")
            guard let xmlData = archive.extractOptionalData(path: fullPath),
                  let doc = try? XMLHelpers.parseDocument(data: xmlData),
                  let root = doc.rootElement() else {
                continue
            }

            var lines: [String] = []
            for p in root.children(named: "p") {
                var buf = ""
                var imgs: [WordImageRef] = []
                var cids: [String] = []
                extractInlineParagraphContent(
                    from: p,
                    relsMap: [:],
                    archive: archive,
                    text: &buf,
                    images: &imgs,
                    commentIds: &cids
                )
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
            let combined = lines.joined(separator: " | ")
            if !combined.isEmpty {
                if isHeader && !headers.contains(combined) {
                    headers.append(combined)
                } else if isFooter && !footers.contains(combined) {
                    footers.append(combined)
                }
            }
        }
        return (headers, footers)
    }
}
