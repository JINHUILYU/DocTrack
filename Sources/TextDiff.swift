import Foundation

public enum DiffKind: Equatable, Sendable {
    case equal
    case delete
    case insert
}

public struct DiffSegment: Equatable, Sendable, Identifiable {
    public let id: Int
    public let kind: DiffKind
    public let text: String

    public init(id: Int = 0, kind: DiffKind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

public enum SeqEdit<T> {
    case equal(oldIndex: Int, newIndex: Int, value: T)
    case delete(oldIndex: Int, value: T)
    case insert(newIndex: Int, value: T)
}

/// 通用 Myers O(ND) 序列差分与中英文技术文本内联分词对比算法
public enum TextDiff {

    // MARK: - Generic Myers Sequence Diff

    public static func diffElements<T: Equatable>(_ old: [T], _ new: [T], maxEditLimit: Int = 1600) -> [SeqEdit<T>] {
        let n = old.count
        let m = new.count
        if n == 0 && m == 0 { return [] }
        if n == 0 {
            return new.enumerated().map { .insert(newIndex: $0.offset, value: $0.element) }
        }
        if m == 0 {
            return old.enumerated().map { .delete(oldIndex: $0.offset, value: $0.element) }
        }

        // 裁剪公共前缀与公共后缀，显著降低实际 Myers 搜索空间
        var prefixLen = 0
        while prefixLen < n && prefixLen < m && old[prefixLen] == new[prefixLen] {
            prefixLen += 1
        }
        if prefixLen == n && prefixLen == m {
            return (0..<n).map { .equal(oldIndex: $0, newIndex: $0, value: old[$0]) }
        }

        var suffixLen = 0
        while (prefixLen + suffixLen < n)
                && (prefixLen + suffixLen < m)
                && old[n - 1 - suffixLen] == new[m - 1 - suffixLen] {
            suffixLen += 1
        }

        var result: [SeqEdit<T>] = []
        result.reserveCapacity(n + m)
        for i in 0..<prefixLen {
            result.append(.equal(oldIndex: i, newIndex: i, value: old[i]))
        }

        let midOld = Array(old[prefixLen..<(n - suffixLen)])
        let midNew = Array(new[prefixLen..<(m - suffixLen)])

        if midOld.isEmpty {
            for (idx, val) in midNew.enumerated() {
                result.append(.insert(newIndex: prefixLen + idx, value: val))
            }
        } else if midNew.isEmpty {
            for (idx, val) in midOld.enumerated() {
                result.append(.delete(oldIndex: prefixLen + idx, value: val))
            }
        } else {
            let midEdits = myersCore(midOld, midNew, oldOffset: prefixLen, newOffset: prefixLen, maxD: maxEditLimit)
            result.append(contentsOf: midEdits)
        }

        for i in 0..<suffixLen {
            let oi = n - suffixLen + i
            let ni = m - suffixLen + i
            result.append(.equal(oldIndex: oi, newIndex: ni, value: old[oi]))
        }
        return result
    }

    private static func myersCore<T: Equatable>(
        _ a: [T],
        _ b: [T],
        oldOffset: Int,
        newOffset: Int,
        maxD: Int
    ) -> [SeqEdit<T>] {
        let n = a.count
        let m = b.count
        let maxSteps = min(n + m, maxD)
        let offset = n + m + 2
        var v = Array(repeating: 0, count: 2 * offset + 2)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(maxSteps + 1, 256))

        var reachedEnd = false
        var finalD = 0

        for d in 0...maxSteps {
            for k in stride(from: -d, through: d, by: 2) {
                let idx = k + offset
                var x: Int
                if k == -d || (k != d && v[idx - 1] < v[idx + 1]) {
                    x = v[idx + 1]
                } else {
                    x = v[idx - 1] + 1
                }
                var y = x - k
                while x < n && y < m && a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[idx] = x
                if x >= n && y >= m {
                    // 仅保存活跃区间快照以节约内存
                    let sliceStart = -d + offset - 1
                    let sliceEnd = d + offset + 1
                    trace.append(Array(v[sliceStart...sliceEnd]))
                    reachedEnd = true
                    finalD = d
                    break
                }
            }
            if reachedEnd { break }
            let sliceStart = -d + offset - 1
            let sliceEnd = d + offset + 1
            trace.append(Array(v[sliceStart...sliceEnd]))
        }

        if !reachedEnd {
            // 超出极大编辑距离阈值时优雅退化为整块替换，防止大文本卡顿
            var fallback: [SeqEdit<T>] = []
            fallback.reserveCapacity(n + m)
            for (i, item) in a.enumerated() {
                fallback.append(.delete(oldIndex: oldOffset + i, value: item))
            }
            for (j, item) in b.enumerated() {
                fallback.append(.insert(newIndex: newOffset + j, value: item))
            }
            return fallback
        }

        // 回溯编辑路径
        var edits: [SeqEdit<T>] = []
        var x = n
        var y = m
        for d in stride(from: finalD, through: 1, by: -1) {
            let prevV = trace[d - 1]
            let prevBase = -(d - 1) - 1 // prevV[0] 对应 k = -(d - 1) - 1
            let k = x - y

            let prevK: Int
            if k == -d {
                prevK = k + 1
            } else if k == d {
                prevK = k - 1
            } else {
                let leftVal = prevV[(k - 1) - prevBase]
                let rightVal = prevV[(k + 1) - prevBase]
                prevK = (leftVal < rightVal) ? (k + 1) : (k - 1)
            }

            let prevX = prevV[prevK - prevBase]
            let prevY = prevX - prevK

            while x > prevX && y > prevY {
                x -= 1
                y -= 1
                edits.append(.equal(oldIndex: oldOffset + x, newIndex: newOffset + y, value: a[x]))
            }
            if x == prevX {
                y -= 1
                edits.append(.insert(newIndex: newOffset + y, value: b[y]))
            } else {
                x -= 1
                edits.append(.delete(oldIndex: oldOffset + x, value: a[x]))
            }
        }

        while x > 0 && y > 0 {
            x -= 1
            y -= 1
            edits.append(.equal(oldIndex: oldOffset + x, newIndex: newOffset + y, value: a[x]))
        }

        return edits.reversed()
    }

    // MARK: - CJK + Technical Identifier Inline Diff

    public static func inlineDiff(old: String, new: String) -> [DiffSegment] {
        if old == new {
            return old.isEmpty ? [] : [DiffSegment(id: 0, kind: .equal, text: old)]
        }
        if old.isEmpty {
            return [DiffSegment(id: 0, kind: .insert, text: new)]
        }
        if new.isEmpty {
            return [DiffSegment(id: 0, kind: .delete, text: old)]
        }

        let oldTokens = tokenizeTechnicalText(old)
        let newTokens = tokenizeTechnicalText(new)
        let edits = diffElements(oldTokens, newTokens, maxEditLimit: 1800)

        var rawSegments: [(kind: DiffKind, text: String)] = []
        for edit in edits {
            switch edit {
            case .equal(_, _, let tok):
                appendCoalesced(&rawSegments, kind: .equal, text: tok)
            case .delete(_, let tok):
                appendCoalesced(&rawSegments, kind: .delete, text: tok)
            case .insert(_, let tok):
                appendCoalesced(&rawSegments, kind: .insert, text: tok)
            }
        }

        return rawSegments.enumerated().map { idx, item in
            DiffSegment(id: idx, kind: item.kind, text: item.text)
        }
    }

    private static func appendCoalesced(
        _ list: inout [(kind: DiffKind, text: String)],
        kind: DiffKind,
        text: String
    ) {
        guard !text.isEmpty else { return }
        if let last = list.last, last.kind == kind {
            list[list.count - 1].text.append(text)
        } else {
            list.append((kind: kind, text: text))
        }
    }

    /// 针对中英文混排工程文档的分词器：
    /// - 连续 ASCII 字母/数字/下划线/小数点（如 `50ms`、`0x01`、`HLR_001`、`v2.1`）合并为完整词元，避免单字母碎片；
    /// - 中文汉字与标点单字切分，实现字符级精准高亮。
    public static func tokenizeTechnicalText(_ text: String) -> [String] {
        var tokens: [String] = []
        var asciiBuf = ""
        var spaceBuf = ""

        func flushASCII() {
            if !asciiBuf.isEmpty {
                tokens.append(asciiBuf)
                asciiBuf = ""
            }
        }
        func flushSpace() {
            if !spaceBuf.isEmpty {
                tokens.append(spaceBuf)
                spaceBuf = ""
            }
        }

        for ch in text {
            if ch == " " || ch == "\t" {
                flushASCII()
                spaceBuf.append(ch)
            } else if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == ".") {
                flushSpace()
                asciiBuf.append(ch)
            } else {
                flushASCII()
                flushSpace()
                tokens.append(String(ch))
            }
        }
        flushASCII()
        flushSpace()
        return tokens
    }

    // MARK: - Similarity Scoring (0.0 ... 1.0)

    public static func similarity(_ a: String, _ b: String) -> Double {
        let sa = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let sb = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if sa == sb { return 1.0 }
        if sa.isEmpty || sb.isEmpty { return 0.0 }

        let charsA = Array(sa)
        let charsB = Array(sb)
        if charsA.count == 1 || charsB.count == 1 {
            return sa.contains(sb) || sb.contains(sa) ? 0.5 : 0.0
        }

        var bigramsA: [UInt64: Int] = [:]
        bigramsA.reserveCapacity(charsA.count)
        for i in 0..<(charsA.count - 1) {
            let h = (UInt64(charsA[i].unicodeScalars.first?.value ?? 0) << 32)
                | UInt64(charsA[i + 1].unicodeScalars.first?.value ?? 0)
            bigramsA[h, default: 0] += 1
        }

        var intersection = 0
        for i in 0..<(charsB.count - 1) {
            let h = (UInt64(charsB[i].unicodeScalars.first?.value ?? 0) << 32)
                | UInt64(charsB[i + 1].unicodeScalars.first?.value ?? 0)
            if let cnt = bigramsA[h], cnt > 0 {
                intersection += 1
                bigramsA[h] = cnt - 1
            }
        }

        let dice = (2.0 * Double(intersection)) / Double((charsA.count - 1) + (charsB.count - 1))

        // 若共享前缀标识符（如章节号 "3.2 " 或需求编号 "[HLR-001]"），适当给予结构锚点加成
        let commonPrefixCount = zip(charsA, charsB).prefix(while: { $0 == $1 }).count
        let prefixBonus = commonPrefixCount >= 4 ? min(0.18, Double(commonPrefixCount) * 0.02) : 0.0
        return min(1.0, dice + prefixBonus)
    }
}
