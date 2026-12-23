import SwiftUI
import AppKit

// MARK: - High-Contrast Adaptive Diff Palette (Light & Dark Mode)

enum DiffPalette {
    static let deleteText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.99, green: 0.65, blue: 0.65, alpha: 1.0)
            : NSColor(calibratedRed: 0.62, green: 0.10, blue: 0.10, alpha: 1.0)
    })

    static let deleteBg = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.55, green: 0.11, blue: 0.11, alpha: 0.42)
            : NSColor(calibratedRed: 0.99, green: 0.87, blue: 0.87, alpha: 1.0)
    })

    static let insertText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.53, green: 0.94, blue: 0.67, alpha: 1.0)
            : NSColor(calibratedRed: 0.08, green: 0.42, blue: 0.20, alpha: 1.0)
    })

    static let insertBg = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.08, green: 0.35, blue: 0.18, alpha: 0.48)
            : NSColor(calibratedRed: 0.85, green: 0.98, blue: 0.89, alpha: 1.0)
    })

    static let addedRowBg = Color.green.opacity(0.08)
    static let deletedRowBg = Color.red.opacity(0.08)
    static let modifiedCellBg = Color.orange.opacity(0.11)
}

// MARK: - Inline AttributedString Diff Renderer

struct InlineDiffText: View {
    let segments: [DiffSegment]
    var font: Font = .system(size: 13.5)
    var placeholderIfEmpty: String = ""

    var body: some View {
        if segments.isEmpty {
            if !placeholderIfEmpty.isEmpty {
                Text(placeholderIfEmpty)
                    .font(font)
                    .foregroundStyle(.tertiary)
            }
        } else {
            Text(buildAttributedString())
                .font(font)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func buildAttributedString() -> AttributedString {
        var combined = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text)
            switch seg.kind {
            case .equal:
                break
            case .delete:
                part.foregroundColor = DiffPalette.deleteText
                part.backgroundColor = DiffPalette.deleteBg
                part.strikethroughStyle = .single
            case .insert:
                part.foregroundColor = DiffPalette.insertText
                part.backgroundColor = DiffPalette.insertBg
            }
            combined.append(part)
        }
        return combined
    }
}

// MARK: - Word (.docx) Visual Diff Canvas

struct WordDiffCanvasView: View {
    let diff: WordDocumentDiff
    let onlyShowChanges: Bool
    let searchQuery: String

    private var filteredItems: [WordBlockDiffItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return diff.items.filter { item in
            if onlyShowChanges && !item.kind.isChanged {
                return false
            }
            guard !query.isEmpty else { return true }
            return blockMatchesQuery(item.kind, query: query)
                || (item.sectionContext?.lowercased().contains(query) == true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部统计摘要条
            HStack(spacing: 10) {
                DiffStatBadge(text: "+\(diff.addedCount) 新增块", color: .green)
                DiffStatBadge(text: "~\(diff.modifiedCount) 修改块", color: .orange)
                DiffStatBadge(text: "-\(diff.deletedCount) 删除块", color: .red)
                if !diff.commentDiffs.isEmpty {
                    DiffStatBadge(text: "批注变更 \(diff.commentDiffs.count)", color: .purple)
                }
                if diff.headerChanges != nil || diff.footerChanges != nil {
                    DiffStatBadge(text: "页眉/页脚变更", color: .blue)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if diff.isIdentical && onlyShowChanges {
                EmptyDiffStateView(
                    icon: "checkmark.seal.fill",
                    title: "两个版本的 Word 文档内容完全一致",
                    subtitle: "段落正文、标题结构、内嵌表格、图片与批注均无差异。可切换右上角「全部内容」预览完整解析结构。"
                )
            } else if filteredItems.isEmpty && diff.commentDiffs.isEmpty && diff.headerChanges == nil && diff.footerChanges == nil {
                EmptyDiffStateView(
                    icon: "magnifyingglass",
                    title: "没有匹配当前筛选条件的段落或表格",
                    subtitle: "请清空搜索词或切换为「全部内容」模式查看完整文档。"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let hSegs = diff.headerChanges {
                            MetadataDiffBanner(label: "页眉变更", segments: hSegs)
                        }
                        if let fSegs = diff.footerChanges {
                            MetadataDiffBanner(label: "页脚变更", segments: fSegs)
                        }

                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                            let prevSection = index > 0 ? filteredItems[index - 1].sectionContext : nil
                            if onlyShowChanges,
                               let sec = item.sectionContext,
                               sec != prevSection {
                                HStack(spacing: 6) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.indigo)
                                    Text("所属章节：\(sec)")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.indigo)
                                }
                                .padding(.top, index == 0 ? 2 : 8)
                                .padding(.horizontal, 4)
                            }

                            WordBlockCardView(kind: item.kind, onlyShowChanges: onlyShowChanges)
                        }

                        if !diff.commentDiffs.isEmpty {
                            WordCommentsDiffSection(comments: diff.commentDiffs)
                                .padding(.top, 10)
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    private func blockMatchesQuery(_ kind: WordBlockDiffKind, query: String) -> Bool {
        switch kind {
        case .unchangedParagraph(let p), .addedParagraph(let p), .deletedParagraph(let p):
            return p.text.lowercased().contains(query)
        case .modifiedParagraph(let o, let n, _, _, _):
            return o.text.lowercased().contains(query) || n.text.lowercased().contains(query)
        case .unchangedTable(let t), .addedTable(let t), .deletedTable(let t):
            return t.rows.contains { row in row.contains { $0.lowercased().contains(query) } }
        case .modifiedTable(let td):
            return td.rows.contains { row in
                row.cells.contains {
                    $0.oldText.lowercased().contains(query) || $0.newText.lowercased().contains(query)
                }
            }
        }
    }
}

private struct MetadataDiffBanner: View {
    let label: String
    let segments: [DiffSegment]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.blue)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.12), in: Capsule())
            InlineDiffText(segments: segments, font: .system(size: 12.5))
            Spacer()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.blue.opacity(0.25), lineWidth: 1)
        )
    }
}

private struct WordBlockCardView: View {
    let kind: WordBlockDiffKind
    let onlyShowChanges: Bool

    var body: some View {
        switch kind {
        case .unchangedParagraph(let p):
            paragraphContainer(
                accent: .clear,
                bg: Color(nsColor: .controlBackgroundColor),
                badgeText: p.headingLevel != nil ? "H\(p.headingLevel!)" : "正文",
                badgeColor: .secondary
            ) {
                Text(p.text)
                    .font(paragraphFont(for: p))
                    .textSelection(.enabled)
                imageBadges(p.images)
            }

        case .addedParagraph(let p):
            paragraphContainer(
                accent: .green,
                bg: DiffPalette.addedRowBg,
                badgeText: p.headingLevel != nil ? "+ H\(p.headingLevel!)" : "+ 新增段落",
                badgeColor: .green
            ) {
                InlineDiffText(
                    segments: [DiffSegment(id: 0, kind: .insert, text: p.text)],
                    font: paragraphFont(for: p)
                )
                imageBadges(p.images)
            }

        case .deletedParagraph(let p):
            paragraphContainer(
                accent: .red,
                bg: DiffPalette.deletedRowBg,
                badgeText: p.headingLevel != nil ? "- H\(p.headingLevel!)" : "- 删除段落",
                badgeColor: .red
            ) {
                InlineDiffText(
                    segments: [DiffSegment(id: 0, kind: .delete, text: p.text)],
                    font: paragraphFont(for: p)
                )
                imageBadges(p.images)
            }

        case .modifiedParagraph(let oldP, let newP, let segments, let styleChanged, let imagesChanged):
            paragraphContainer(
                accent: .orange,
                bg: Color(nsColor: .controlBackgroundColor),
                badgeText: newP.headingLevel != nil ? "~ H\(newP.headingLevel!)" : "~ 修改段落",
                badgeColor: .orange
            ) {
                InlineDiffText(segments: segments, font: paragraphFont(for: newP))
                if styleChanged {
                    Text("样式变更：\(oldP.styleName ?? "正文") → \(newP.styleName ?? "正文")")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                if imagesChanged {
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 11))
                        Text("内嵌图片变更：\(oldP.images.map(\.summaryLabel).joined(separator: ", ")) → \(newP.images.map(\.summaryLabel).joined(separator: ", "))")
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(.orange)
                }
            }

        case .unchangedTable(let tbl):
            PlainWordTableCard(table: tbl, statusLabel: "表格 #\(tbl.index)", accent: .secondary.opacity(0.25))

        case .addedTable(let tbl):
            PlainWordTableCard(table: tbl, statusLabel: "+ 新增表格 #\(tbl.index)", accent: .green)

        case .deletedTable(let tbl):
            PlainWordTableCard(table: tbl, statusLabel: "- 删除表格 #\(tbl.index)", accent: .red)

        case .modifiedTable(let tblDiff):
            ModifiedWordTableCard(diff: tblDiff, onlyShowChanges: onlyShowChanges)
        }
    }

    private func paragraphFont(for p: WordParagraph) -> Font {
        switch p.headingLevel {
        case 1: return .system(size: 18, weight: .bold)
        case 2: return .system(size: 15.5, weight: .semibold)
        case 3: return .system(size: 14.5, weight: .semibold)
        case .some: return .system(size: 13.5, weight: .semibold)
        case .none: return .system(size: 13.5)
        }
    }

    @ViewBuilder
    private func imageBadges(_ images: [WordImageRef]) -> some View {
        if !images.isEmpty {
            HStack(spacing: 6) {
                ForEach(images, id: \.self) { img in
                    Label(img.summaryLabel, systemImage: "photo")
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func paragraphContainer<Content: View>(
        accent: Color,
        bg: Color,
        badgeText: String,
        badgeColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(badgeText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(badgeColor)
                .frame(width: 74, alignment: .leading)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 9).fill(bg))
        .overlay(alignment: .leading) {
            if accent != .clear {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: 4)
                    .padding(.vertical, 4)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct PlainWordTableCard: View {
    let table: WordTable
    let statusLabel: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(statusLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent == .green ? .green : (accent == .red ? .red : .secondary))

            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { rIdx, row in
                        HStack(spacing: 0) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(cell)
                                    .font(.system(size: 12.5, weight: rIdx == 0 ? .semibold : .regular))
                                    .textSelection(.enabled)
                                    .frame(width: 170, alignment: .topLeading)
                                    .padding(7)
                                    .border(Color.primary.opacity(0.08), width: 0.5)
                            }
                        }
                        .background(rIdx == 0 ? Color.primary.opacity(0.05) : Color.clear)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(accent.opacity(0.45), lineWidth: 1))
    }
}

private struct ModifiedWordTableCard: View {
    let diff: WordTableDiff
    let onlyShowChanges: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("~ 修改表格 #\(diff.newTableIndex ?? diff.oldTableIndex ?? 1)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                if diff.addedRowCount > 0 {
                    DiffStatBadge(text: "+\(diff.addedRowCount) 行", color: .green)
                }
                if diff.modifiedRowCount > 0 {
                    DiffStatBadge(text: "~\(diff.modifiedRowCount) 行", color: .orange)
                }
                if diff.deletedRowCount > 0 {
                    DiffStatBadge(text: "-\(diff.deletedRowCount) 行", color: .red)
                }
            }

            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.rows.enumerated()), id: \.element.id) { idx, row in
                        if !onlyShowChanges || idx == 0 || row.kind != .unchanged {
                            HStack(alignment: .top, spacing: 0) {
                                Text(rowPrefix(row.kind))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(rowColor(row.kind))
                                    .frame(width: 36, alignment: .center)
                                    .padding(.vertical, 7)

                                ForEach(row.cells) { cell in
                                    InlineDiffText(
                                        segments: cell.segments,
                                        font: .system(size: 12.5, weight: idx == 0 ? .semibold : .regular)
                                    )
                                    .frame(width: 210, alignment: .topLeading)
                                    .padding(7)
                                    .background(cell.isChanged && row.kind == .modified ? DiffPalette.modifiedCellBg : Color.clear)
                                    .border(Color.primary.opacity(0.08), width: 0.5)
                                }
                            }
                            .background(rowBackground(row.kind, isFirst: idx == 0))
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.45), lineWidth: 1))
    }

    private func rowPrefix(_ kind: WordTableRowChangeKind) -> String {
        switch kind {
        case .unchanged: return ""
        case .added: return "+"
        case .deleted: return "-"
        case .modified: return "~"
        }
    }

    private func rowColor(_ kind: WordTableRowChangeKind) -> Color {
        switch kind {
        case .unchanged: return .secondary
        case .added: return .green
        case .deleted: return .red
        case .modified: return .orange
        }
    }

    private func rowBackground(_ kind: WordTableRowChangeKind, isFirst: Bool) -> Color {
        switch kind {
        case .added: return DiffPalette.addedRowBg
        case .deleted: return DiffPalette.deletedRowBg
        case .modified: return Color.clear
        case .unchanged: return isFirst ? Color.primary.opacity(0.05) : Color.clear
        }
    }
}

private struct WordCommentsDiffSection: View {
    let comments: [WordCommentDiffItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Word 审阅批注变更（\(comments.count)）", systemImage: "text.bubble.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.purple)

            ForEach(comments) { item in
                switch item.kind {
                case .added(let c):
                    commentRow(badge: "+ 新增批注", color: .green, author: c.author, date: c.date, segments: [
                        DiffSegment(id: 0, kind: .insert, text: c.text)
                    ])
                case .deleted(let c):
                    commentRow(badge: "- 删除批注", color: .red, author: c.author, date: c.date, segments: [
                        DiffSegment(id: 0, kind: .delete, text: c.text)
                    ])
                case .modified(_, let nc, let segs):
                    commentRow(badge: "~ 修改批注", color: .orange, author: nc.author, date: nc.date, segments: segs)
                }
            }
        }
    }

    private func commentRow(badge: String, color: Color, author: String, date: String, segments: [DiffSegment]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(badge)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                Text(author)
                    .font(.system(size: 12, weight: .semibold))
                if !date.isEmpty {
                    Text(date)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            InlineDiffText(segments: segments, font: .system(size: 12.5))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Excel (.xlsx / .xlsm / .csv) 2D Primary-Key & Formula Diff Canvas

struct SpreadsheetDiffCanvasView: View {
    let diff: SpreadsheetWorkbookDiff
    @Binding var selectedSheetName: String?
    let onlyShowChanges: Bool
    let showFormulasAlways: Bool
    let searchQuery: String
    let onChangeAlignmentMode: (String, SpreadsheetAlignmentMode) -> Void

    private var activeSheet: SpreadsheetSheetDiff? {
        if let name = selectedSheetName,
           let matched = diff.sheets.first(where: { $0.name == name }) {
            return matched
        }
        return diff.sheets.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. 多工作表切换标签栏
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(diff.sheets) { sheet in
                        SheetTabPill(
                            sheet: sheet,
                            isSelected: activeSheet?.name == sheet.name
                        ) {
                            selectedSheetName = sheet.name
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if let sheet = activeSheet {
                // 2. 主键对齐策略与工作表级指标栏
                HStack(spacing: 10) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.blue)
                    Text(sheet.alignmentSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    if sheet.addedRowCount > 0 {
                        DiffStatBadge(text: "+\(sheet.addedRowCount) 行", color: .green)
                    }
                    if sheet.modifiedRowCount > 0 {
                        DiffStatBadge(text: "~\(sheet.modifiedRowCount) 行", color: .orange)
                    }
                    if sheet.deletedRowCount > 0 {
                        DiffStatBadge(text: "-\(sheet.deletedRowCount) 行", color: .red)
                    }
                    if sheet.movedRowCount > 0 {
                        DiffStatBadge(text: "↕\(sheet.movedRowCount) 移位", color: .teal)
                    }
                    if sheet.formulaChangeCount > 0 {
                        DiffStatBadge(text: "fx 公式改 \(sheet.formulaChangeCount)", color: .purple)
                    }
                    if sheet.recalculatedCount > 0 {
                        DiffStatBadge(text: "fx 重算 \(sheet.recalculatedCount)", color: .blue)
                    }

                    Menu {
                        Button {
                            onChangeAlignmentMode(sheet.name, .autoPrimaryKey)
                        } label: {
                            menuCheckLabel("自动识别主键列（推荐）", active: sheet.appliedMode == .autoPrimaryKey)
                        }

                        if !sheet.candidateColumns.isEmpty {
                            Divider()
                            ForEach(sheet.candidateColumns) { cand in
                                Button {
                                    onChangeAlignmentMode(sheet.name, .primaryKeyColumn(cand.colIndex))
                                } label: {
                                    menuCheckLabel(
                                        "按 \(cand.displayTitle) 作为主键",
                                        active: sheet.appliedMode == .primaryKeyColumn(cand.colIndex)
                                    )
                                }
                            }
                        }

                        Divider()
                        Button {
                            onChangeAlignmentMode(sheet.name, .contentSimilarity)
                        } label: {
                            menuCheckLabel("按整行内容智能对齐（无主键）", active: sheet.appliedMode == .contentSimilarity)
                        }
                        Button {
                            onChangeAlignmentMode(sheet.name, .strictRowNumber)
                        } label: {
                            menuCheckLabel("按绝对行号 1:1 顺序对比", active: sheet.appliedMode == .strictRowNumber)
                        }
                    } label: {
                        Label(alignmentMenuButtonTitle(for: sheet), systemImage: "slider.horizontal.3")
                            .font(.system(size: 12))
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.04))

                Divider()

                // 3. 二维冻结表头网格渲染
                SpreadsheetGridBodyView(
                    sheet: sheet,
                    onlyShowChanges: onlyShowChanges,
                    showFormulasAlways: showFormulasAlways,
                    searchQuery: searchQuery
                )
            } else {
                EmptyDiffStateView(
                    icon: "tablecells",
                    title: "工作簿中没有可显示的工作表",
                    subtitle: "所选版本可能为空文件。"
                )
            }
        }
    }

    private func alignmentMenuButtonTitle(for sheet: SpreadsheetSheetDiff) -> String {
        switch sheet.appliedMode {
        case .autoPrimaryKey:
            if let kc = sheet.effectiveKeyNewCol {
                return "主键：自动（列 \(SpreadsheetParser.columnIndexToLetters(kc))）"
            }
            return "对齐：自动智能识别"
        case .primaryKeyColumn(let c):
            return "主键：列 \(SpreadsheetParser.columnIndexToLetters(c))"
        case .contentSimilarity:
            return "对齐：整行内容"
        case .strictRowNumber:
            return "对齐：绝对行号"
        }
    }

    private func menuCheckLabel(_ text: String, active: Bool) -> Text {
        Text(active ? "✓ \(text)" : text)
    }
}

private struct SheetTabPill: View {
    let sheet: SpreadsheetSheetDiff
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(sheet.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                if sheet.totalChangedRows > 0 {
                    Text("\(sheet.totalChangedRows)")
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(dotColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(dotColor)
                } else if sheet.sheetStatus == .added {
                    Text("新表")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.green)
                } else if sheet.sheetStatus == .deleted {
                    Text("已删")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var dotColor: Color {
        switch sheet.sheetStatus {
        case .unchanged: return .secondary.opacity(0.5)
        case .added: return .green
        case .deleted: return .red
        case .modified: return .orange
        }
    }
}

private struct SpreadsheetGridBodyView: View {
    let sheet: SpreadsheetSheetDiff
    let onlyShowChanges: Bool
    let showFormulasAlways: Bool
    let searchQuery: String

    private var visibleRows: [SpreadsheetRowDiff] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sheet.rows.filter { row in
            // 表头行默认保留以便提供列语义（表头已在 pinned header 中展示，若表头本身没改动则在数据流里跳过重复展示）
            if row.status == .header && !row.hasChanges {
                return false
            }
            if onlyShowChanges && !row.hasChanges {
                return false
            }
            guard !q.isEmpty else { return true }
            return row.cells.contains {
                $0.oldCell.value.lowercased().contains(q)
                    || $0.newCell.value.lowercased().contains(q)
                    || ($0.oldCell.formula?.lowercased().contains(q) == true)
                    || ($0.newCell.formula?.lowercased().contains(q) == true)
            }
        }
    }

    private var columnWidths: [CGFloat] {
        sheet.columns.enumerated().map { cIdx, col in
            var maxChars = max(col.headerTitle.count + 4, 6)
            for row in sheet.rows.prefix(80) where cIdx < row.cells.count {
                let cell = row.cells[cIdx]
                let len = max(cell.newCell.value.count, cell.oldCell.value.count)
                let fLen = max(cell.newCell.formula?.count ?? 0, cell.oldCell.formula?.count ?? 0)
                maxChars = max(maxChars, min(42, max(len, fLen)))
            }
            let estimated = CGFloat(maxChars) * 9.5 + 24
            return min(max(estimated, 110), 310)
        }
    }

    var body: some View {
        let widths = columnWidths
        if sheet.sheetStatus == .unchanged && sheet.totalChangedRows == 0 && onlyShowChanges {
            EmptyDiffStateView(
                icon: "checkmark.seal.fill",
                title: "工作表「\(sheet.name)」在两个版本间完全一致",
                subtitle: "单元格值、公式及行列结构均无变化。可切换右上角「全部内容」查看完整表格数据。"
            )
        } else if visibleRows.isEmpty {
            EmptyDiffStateView(
                icon: "magnifyingglass",
                title: "当前工作表没有符合筛选条件的变更行",
                subtitle: "可清空搜索关键词或切换至「全部内容」查看所有数据行。"
            )
        } else {
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(visibleRows) { row in
                            SpreadsheetDiffRowView(
                                row: row,
                                widths: widths,
                                showFormulasAlways: showFormulasAlways
                            )
                        }
                    } header: {
                        SpreadsheetHeaderRowView(columns: sheet.columns, widths: widths)
                    }
                }
            }
        }
    }
}

private struct SpreadsheetHeaderRowView: View {
    let columns: [AlignedSpreadsheetColumn]
    let widths: [CGFloat]

    var body: some View {
        HStack(spacing: 0) {
            Text("行号(旧→新)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .center)
                .padding(.vertical, 8)
                .border(Color.primary.opacity(0.1), width: 0.5)

            Text("状态")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .center)
                .padding(.vertical, 8)
                .border(Color.primary.opacity(0.1), width: 0.5)

            ForEach(Array(columns.enumerated()), id: \.element.id) { idx, col in
                HStack(spacing: 4) {
                    if col.isPrimaryKey {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.blue)
                    }
                    Text(col.headerTitle.isEmpty ? col.columnLetter : "\(col.columnLetter) · \(col.headerTitle)")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    columnStatusPill(col.status)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .frame(width: idx < widths.count ? widths[idx] : 150, alignment: .leading)
                .border(Color.primary.opacity(0.1), width: 0.5)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func columnStatusPill(_ status: SpreadsheetColumnStatus) -> some View {
        switch status {
        case .unchanged:
            EmptyView()
        case .added:
            Text("+新列")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.green)
        case .deleted:
            Text("-删列")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.red)
        case .renamed(let oldHeader):
            Text("原:\(oldHeader)")
                .font(.system(size: 9.5))
                .foregroundStyle(.orange)
        }
    }
}

private struct SpreadsheetDiffRowView: View {
    let row: SpreadsheetRowDiff
    let widths: [CGFloat]
    let showFormulasAlways: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(rowNumberLabel)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .center)
                .padding(.vertical, 7)

            Text(statusText)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(statusColor)
                .frame(width: 58, alignment: .center)
                .padding(.vertical, 7)

            ForEach(Array(row.cells.enumerated()), id: \.element.id) { idx, cell in
                SpreadsheetCellDiffView(cell: cell, showFormulasAlways: showFormulasAlways)
                    .frame(width: idx < widths.count ? widths[idx] : 150, alignment: .topLeading)
                    .frame(minHeight: 30, alignment: .topLeading)
                    .background(cellHighlight(for: cell))
                    .border(Color.primary.opacity(0.07), width: 0.5)
            }
        }
        .background(rowBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.5)
        }
    }

    private var rowNumberLabel: String {
        switch (row.oldRowNumber, row.newRowNumber) {
        case (let o?, let n?):
            return o == n ? "\(n)" : "\(o)→\(n)"
        case (let o?, nil):
            return "\(o)→"
        case (nil, let n?):
            return "→\(n)"
        case (nil, nil):
            return ""
        }
    }

    private var statusText: String {
        switch row.status {
        case .header: return "表头"
        case .unchanged: return ""
        case .added: return "+新增"
        case .deleted: return "-删除"
        case .modified: return "~修改"
        case .moved: return "↕移位"
        }
    }

    private var statusColor: Color {
        switch row.status {
        case .header, .unchanged: return .secondary
        case .added: return .green
        case .deleted: return .red
        case .modified: return .orange
        case .moved: return .teal
        }
    }

    private var rowBackground: Color {
        switch row.status {
        case .added: return DiffPalette.addedRowBg
        case .deleted: return DiffPalette.deletedRowBg
        default: return .clear
        }
    }

    private func cellHighlight(for cell: SpreadsheetCellDiff) -> Color {
        guard row.status == .modified || row.status == .header else { return .clear }
        switch cell.kind {
        case .unchanged:
            return .clear
        case .formulaAndValueChanged, .formulaOnlyChanged:
            return Color.purple.opacity(0.11)
        case .formulaRecalculated:
            return Color.blue.opacity(0.09)
        default:
            return DiffPalette.modifiedCellBg
        }
    }
}

private struct SpreadsheetCellDiffView: View {
    let cell: SpreadsheetCellDiff
    let showFormulasAlways: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            InlineDiffText(segments: cell.valueSegments, font: .system(size: 12.5))

            switch cell.kind {
            case .formulaAndValueChanged, .formulaOnlyChanged:
                VStack(alignment: .leading, spacing: 2) {
                    Text("fx 公式变更")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.purple)
                    InlineDiffText(
                        segments: TextDiff.inlineDiff(
                            old: cell.oldCell.formula ?? "（无公式）",
                            new: cell.newCell.formula ?? "（无公式）"
                        ),
                        font: .system(size: 11, design: .monospaced)
                    )
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))

            case .formulaRecalculated:
                if let f = cell.newCell.formula {
                    Text("fx 重算(公式未变): \(f)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                }

            case .added:
                if let f = cell.newCell.formula {
                    Text("fx \(f)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.green)
                }

            case .deleted:
                if let f = cell.oldCell.formula {
                    Text("fx \(f)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.red)
                }

            case .unchanged:
                if showFormulasAlways, let f = cell.newCell.formula {
                    Text("fx \(f)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

            case .valueChanged:
                EmptyView()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

// MARK: - Shared UI Badges & Empty States

struct DiffStatBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct EmptyDiffStateView: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
