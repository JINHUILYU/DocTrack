import Foundation

/// 生成独立可分享的 HTML5 差异审阅报告（支持 Word 与 Excel/CSV）
public enum HTMLReportExporter {

    public static func exportWordReport(
        fileName: String,
        baseLabel: String,
        targetLabel: String,
        diff: WordDocumentDiff,
        onlyChanges: Bool
    ) -> String {
        var body = ""
        body.append("""
        <div class="summary-bar">
          <span class="badge add">+\(diff.addedCount) 新增块</span>
          <span class="badge mod">~\(diff.modifiedCount) 修改块</span>
          <span class="badge del">-\(diff.deletedCount) 删除块</span>
          <span class="badge info">批注变更 \(diff.commentDiffs.count)</span>
        </div>
        """)

        var lastSection: String?
        for item in diff.items {
            if onlyChanges && !item.kind.isChanged { continue }
            if let sec = item.sectionContext, sec != lastSection {
                body.append("<div class=\"section-ctx\">§ \(esc(sec))</div>")
                lastSection = sec
            }

            switch item.kind {
            case .unchangedParagraph(let p):
                body.append(renderParagraphCard(cls: "unchanged", tag: "未变", heading: p.headingLevel, html: esc(p.text), images: p.images))
            case .addedParagraph(let p):
                body.append(renderParagraphCard(cls: "added", tag: "+ 新增", heading: p.headingLevel, html: "<ins>\(esc(p.text))</ins>", images: p.images))
            case .deletedParagraph(let p):
                body.append(renderParagraphCard(cls: "deleted", tag: "- 删除", heading: p.headingLevel, html: "<del>\(esc(p.text))</del>", images: p.images))
            case .modifiedParagraph(let oldP, let newP, let segs, let styleChanged, let imagesChanged):
                var extra = ""
                if styleChanged {
                    extra += "<div class=\"meta-note\">样式变更：\(esc(oldP.styleName ?? "正文")) → \(esc(newP.styleName ?? "正文"))</div>"
                }
                if imagesChanged {
                    let oldImgs = oldP.images.map(\.summaryLabel).joined(separator: ", ")
                    let newImgs = newP.images.map(\.summaryLabel).joined(separator: ", ")
                    extra += "<div class=\"meta-note\">内嵌图片变更：\(esc(oldImgs.isEmpty ? "无" : oldImgs)) → \(esc(newImgs.isEmpty ? "无" : newImgs))</div>"
                }
                body.append(renderParagraphCard(
                    cls: "modified",
                    tag: "~ 修改",
                    heading: newP.headingLevel,
                    html: renderSegmentsHTML(segs) + extra,
                    images: []
                ))
            case .unchangedTable(let tbl):
                body.append(renderPlainWordTable(tbl, cls: "unchanged", label: "表格 #\(tbl.index)"))
            case .addedTable(let tbl):
                body.append(renderPlainWordTable(tbl, cls: "added", label: "+ 新增表格 #\(tbl.index)"))
            case .deletedTable(let tbl):
                body.append(renderPlainWordTable(tbl, cls: "deleted", label: "- 删除表格 #\(tbl.index)"))
            case .modifiedTable(let tblDiff):
                body.append(renderModifiedWordTable(tblDiff, onlyChanges: onlyChanges))
            }
        }

        if !diff.commentDiffs.isEmpty {
            body.append("<h3>批注变更</h3>")
            for cItem in diff.commentDiffs {
                switch cItem.kind {
                case .added(let c):
                    body.append("<div class=\"card added\"><span class=\"pill add\">+ 新增批注</span> <b>\(esc(c.author))</b>：<ins>\(esc(c.text))</ins></div>")
                case .deleted(let c):
                    body.append("<div class=\"card deleted\"><span class=\"pill del\">- 删除批注</span> <b>\(esc(c.author))</b>：<del>\(esc(c.text))</del></div>")
                case .modified(let oc, let nc, let segs):
                    body.append("<div class=\"card modified\"><span class=\"pill mod\">~ 修改批注</span> <b>\(esc(nc.author.isEmpty ? oc.author : nc.author))</b>：\(renderSegmentsHTML(segs))</div>")
                }
            }
        }

        return wrapHTMLDocument(
            title: "\(fileName) · 版本差异对比报告",
            fileName: fileName,
            baseLabel: baseLabel,
            targetLabel: targetLabel,
            body: body
        )
    }

    public static func exportSpreadsheetReport(
        fileName: String,
        baseLabel: String,
        targetLabel: String,
        diff: SpreadsheetWorkbookDiff,
        onlyChanges: Bool
    ) -> String {
        var body = ""
        body.append("""
        <div class="summary-bar">
          <span class="badge add">+\(diff.totalAddedRows) 新增行</span>
          <span class="badge mod">~\(diff.totalModifiedRows) 修改行</span>
          <span class="badge del">-\(diff.totalDeletedRows) 删除行</span>
          <span class="badge fx">fx 公式变更 \(diff.totalFormulaChanges) 处</span>
        </div>
        """)

        for sheet in diff.sheets {
            if onlyChanges && sheet.sheetStatus == .unchanged && sheet.totalChangedRows == 0 {
                continue
            }
            body.append("<h2>工作表：\(esc(sheet.name))</h2>")
            body.append("<div class=\"align-note\">🔑 \(esc(sheet.alignmentSummary))</div>")
            body.append("<div class=\"table-wrap\"><table class=\"grid\"><thead><tr><th class=\"rownum\">行号</th><th class=\"status-col\">状态</th>")
            for col in sheet.columns {
                let pkIcon = col.isPrimaryKey ? "🔑 " : ""
                let title = col.headerTitle.isEmpty ? col.columnLetter : "\(col.columnLetter) · \(col.headerTitle)"
                body.append("<th>\(pkIcon)\(esc(title))</th>")
            }
            body.append("</tr></thead><tbody>")

            for row in sheet.rows {
                if onlyChanges && row.status == .unchanged { continue }
                let rowCls: String
                let statusText: String
                switch row.status {
                case .header: rowCls = "row-header"; statusText = "表头"
                case .unchanged: rowCls = "row-unchanged"; statusText = ""
                case .added: rowCls = "row-added"; statusText = "+ 新增"
                case .deleted: rowCls = "row-deleted"; statusText = "- 删除"
                case .modified: rowCls = "row-modified"; statusText = "~ 修改"
                case .moved: rowCls = "row-moved"; statusText = "↕ 移位"
                }
                let rowNumText = formatRowNum(old: row.oldRowNumber, new: row.newRowNumber)
                body.append("<tr class=\"\(rowCls)\"><td class=\"rownum\">\(esc(rowNumText))</td><td class=\"status-col\">\(esc(statusText))</td>")

                for cell in row.cells {
                    var cellHTML = renderSegmentsHTML(cell.valueSegments)
                    switch cell.kind {
                    case .formulaAndValueChanged, .formulaOnlyChanged:
                        let of = cell.oldCell.formula ?? "（无公式）"
                        let nf = cell.newCell.formula ?? "（无公式）"
                        cellHTML += "<div class=\"fx-diff\">fx: <del>\(esc(of))</del> → <ins>\(esc(nf))</ins></div>"
                    case .formulaRecalculated:
                        if let nf = cell.newCell.formula {
                            cellHTML += "<div class=\"fx-recalc\">fx 重算（公式未变）：\(esc(nf))</div>"
                        }
                    default:
                        if let nf = cell.newCell.formula, cell.kind == .added {
                            cellHTML += "<div class=\"fx-recalc\">fx: \(esc(nf))</div>"
                        }
                    }
                    let tdCls = cell.kind.isChanged ? "cell-changed" : ""
                    body.append("<td class=\"\(tdCls)\">\(cellHTML)</td>")
                }
                body.append("</tr>")
            }
            body.append("</tbody></table></div>")
        }

        return wrapHTMLDocument(
            title: "\(fileName) · 表格版本差异对比报告",
            fileName: fileName,
            baseLabel: baseLabel,
            targetLabel: targetLabel,
            body: body
        )
    }

    // MARK: - Internal Helpers

    private static func renderParagraphCard(
        cls: String,
        tag: String,
        heading: Int?,
        html: String,
        images: [WordImageRef]
    ) -> String {
        let hPrefix = heading != nil ? "<span class=\"h-tag\">H\(heading!)</span> " : ""
        let imgHTML = images.isEmpty
            ? ""
            : "<div class=\"meta-note\">图片：\(esc(images.map(\.summaryLabel).joined(separator: "，")))</div>"
        return """
        <div class="card \(cls)">
          <div class="card-tag">\(esc(tag))</div>
          <div class="card-content">\(hPrefix)\(html)\(imgHTML)</div>
        </div>
        """
    }

    private static func renderPlainWordTable(_ tbl: WordTable, cls: String, label: String) -> String {
        var html = "<div class=\"card \(cls)\"><div class=\"card-tag\">\(esc(label))</div><div class=\"table-wrap\"><table class=\"grid\"><tbody>"
        for row in tbl.rows {
            html.append("<tr>")
            for cell in row {
                html.append("<td>\(esc(cell))</td>")
            }
            html.append("</tr>")
        }
        html.append("</tbody></table></div></div>")
        return html
    }

    private static func renderModifiedWordTable(_ diff: WordTableDiff, onlyChanges: Bool) -> String {
        let num = diff.newTableIndex ?? diff.oldTableIndex ?? 1
        var html = "<div class=\"card modified\"><div class=\"card-tag\">~ 修改表格 #\(num)</div><div class=\"table-wrap\"><table class=\"grid\"><tbody>"
        for (idx, row) in diff.rows.enumerated() {
            if onlyChanges && idx > 0 && row.kind == .unchanged { continue }
            let cls: String
            switch row.kind {
            case .unchanged: cls = ""
            case .added: cls = "row-added"
            case .deleted: cls = "row-deleted"
            case .modified: cls = "row-modified"
            }
            html.append("<tr class=\"\(cls)\">")
            for cell in row.cells {
                let tdCls = cell.isChanged ? "cell-changed" : ""
                html.append("<td class=\"\(tdCls)\">\(renderSegmentsHTML(cell.segments))</td>")
            }
            html.append("</tr>")
        }
        html.append("</tbody></table></div></div>")
        return html
    }

    private static func renderSegmentsHTML(_ segments: [DiffSegment]) -> String {
        var out = ""
        for seg in segments {
            let escaped = esc(seg.text).replacingOccurrences(of: "\n", with: "<br>")
            switch seg.kind {
            case .equal: out.append(escaped)
            case .delete: out.append("<del>\(escaped)</del>")
            case .insert: out.append("<ins>\(escaped)</ins>")
            }
        }
        return out
    }

    private static func formatRowNum(old: Int?, new: Int?) -> String {
        switch (old, new) {
        case (let o?, let n?): return o == n ? "\(n)" : "\(o)→\(n)"
        case (let o?, nil): return "\(o)"
        case (nil, let n?): return "\(n)"
        case (nil, nil): return ""
        }
    }

    private static func esc(_ s: String) -> String {
        XMLHelpers.xmlEscaped(s)
    }

    private static func wrapHTMLDocument(
        title: String,
        fileName: String,
        baseLabel: String,
        targetLabel: String,
        body: String
    ) -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="UTF-8">
        <title>\(esc(title))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; margin: 28px; color: #1d1d1f; background: #f8f9fb; line-height: 1.6; }
          .header { background: #fff; padding: 18px 22px; border-radius: 12px; border: 1px solid #e5e7eb; margin-bottom: 18px; }
          .header h1 { margin: 0 0 6px 0; font-size: 20px; }
          .ver-line { font-size: 13px; color: #4b5563; }
          .summary-bar { display: flex; gap: 10px; margin-bottom: 18px; flex-wrap: wrap; }
          .badge { padding: 4px 10px; border-radius: 999px; font-size: 12px; font-weight: 600; }
          .badge.add { background: #dcfce7; color: #166534; }
          .badge.mod { background: #fef3c7; color: #92400e; }
          .badge.del { background: #fee2e2; color: #991b1b; }
          .badge.fx { background: #ede9fe; color: #5b21b6; }
          .badge.info { background: #e0f2fe; color: #075985; }
          .section-ctx { font-size: 12px; font-weight: 600; color: #4f46e5; margin: 16px 0 6px 4px; }
          .card { background: #fff; border: 1px solid #e5e7eb; border-radius: 10px; padding: 12px 16px; margin-bottom: 10px; display: flex; gap: 14px; align-items: flex-start; }
          .card.added { border-left: 4px solid #16a34a; background: #f0fdf4; }
          .card.deleted { border-left: 4px solid #dc2626; background: #fef2f2; }
          .card.modified { border-left: 4px solid #d97706; }
          .card-tag { font-size: 11px; font-weight: 600; color: #6b7280; min-width: 64px; padding-top: 2px; }
          .card-content { flex: 1; white-space: pre-wrap; word-break: break-word; }
          .h-tag { background: #e0e7ff; color: #3730a3; font-size: 11px; font-weight: 700; padding: 1px 6px; border-radius: 4px; }
          del { background: #fecaca; color: #991b1b; text-decoration: line-through; padding: 0 2px; border-radius: 3px; }
          ins { background: #bbf7d0; color: #166534; text-decoration: none; font-weight: 600; padding: 0 2px; border-radius: 3px; }
          .meta-note { font-size: 12px; color: #6b7280; margin-top: 6px; }
          .align-note { font-size: 13px; color: #1e40af; background: #eff6ff; padding: 8px 12px; border-radius: 8px; margin-bottom: 10px; }
          .table-wrap { overflow-x: auto; background: #fff; border-radius: 10px; border: 1px solid #e5e7eb; margin-bottom: 20px; width: 100%; }
          table.grid { border-collapse: collapse; width: 100%; font-size: 13px; }
          table.grid th, table.grid td { border: 1px solid #e5e7eb; padding: 7px 10px; text-align: left; vertical-align: top; }
          table.grid th { background: #f3f4f6; font-weight: 600; white-space: nowrap; }
          .rownum, .status-col { white-space: nowrap; color: #6b7280; font-size: 12px; background: #f9fafb; }
          .row-added { background: #f0fdf4; }
          .row-deleted { background: #fef2f2; }
          .row-modified td.cell-changed { background: #fffbeb; }
          .fx-diff { margin-top: 4px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; color: #5b21b6; background: #f5f3ff; padding: 2px 6px; border-radius: 4px; }
          .fx-recalc { margin-top: 4px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; color: #0369a1; background: #f0f9ff; padding: 2px 6px; border-radius: 4px; }
        </style>
        </head>
        <body>
          <div class="header">
            <h1>\(esc(fileName))</h1>
            <div class="ver-line">基准版本：<b>\(esc(baseLabel))</b> &nbsp;→&nbsp; 对比目标：<b>\(esc(targetLabel))</b></div>
          </div>
          \(body)
        </body>
        </html>
        """
    }
}
