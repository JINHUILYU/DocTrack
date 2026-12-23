import Foundation
import CoreFoundation

@main
struct DocTrackTestRunner {
    static var passedCount = 0

    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String, file: String = #file, line: Int = #line) rethrows {
        if try condition() {
            passedCount += 1
        } else {
            fputs("❌ Assertion failed (\(file):\(line)): \(message)\n", stderr)
            Foundation.exit(1)
        }
    }

    static func main() throws {
        print("Running DocTrack automated verification suite...")

        try testZipArchiveRoundtrip()
        try testTechnicalTextTokenizerAndDiff()
        try testWordDocxParsingAndDiff()
        try testExcelPrimaryKeyRowAndColumnAlignment()
        try testExcelSharedFormulaAndDualDiff()
        try testCSVGB18030EncodingSupport()
        try testGitLifecycleRollbackAndLosslessBinary()
        try testUpdaterVersionAndChecksumVerification()
        try testSnapshotWatcherAPFSAndUnicodeNormalization()

        print("✅ All \(passedCount) assertions passed.")
    }

    // 1. ZIP 内存级归档与解压测试
    static func testZipArchiveRoundtrip() throws {
        let sampleText = String(repeating: "双通道监控计算单元版本管理测试 payload 12345\n", count: 80)
        let archiveData = try ZipArchive.createArchive(entries: [
            ("word/document.xml", Data(sampleText.utf8)),
            ("empty.txt", Data()),
            ("nested/中文条目.bin", Data([0x00, 0xFF, 0x42, 0x7F]))
        ])

        let reader = try ZipArchive(data: archiveData)
        expect(reader.contains("word/document.xml"), "应包含 word/document.xml")
        expect(reader.contains("word/../nested/中文条目.bin"), "相对路径折叠应正确定位中文条目")

        let extractedText = String(data: try reader.extractData(path: "word/document.xml"), encoding: .utf8)
        expect(extractedText == sampleText, "Deflate 压缩与解压往返内容必须 100% 一致")
        let emptyData = try reader.extractData(path: "empty.txt")
        let binData = try reader.extractData(path: "nested/中文条目.bin")
        expect(emptyData.isEmpty, "空条目解压应为空 Data")
        expect(binData == Data([0x00, 0xFF, 0x42, 0x7F]), "二进制条目应无损还原")
    }

    // 2. 中英文混排技术分词对比测试
    static func testTechnicalTextTokenizerAndDiff() throws {
        let oldStr = "[REQ-001] 监控通道应在 50ms 内完成故障隔离，上报 0x01。"
        let newStr = "[REQ-001] 监控通道应在 20ms 内完成故障检测与隔离，上报 0x02。"
        let segs = TextDiff.inlineDiff(old: oldStr, new: newStr)

        expect(segs.contains(where: { $0.kind == .delete && $0.text == "50ms" }), "50ms 应作为整体技术词元被标记删除")
        expect(segs.contains(where: { $0.kind == .insert && $0.text == "20ms" }), "20ms 应作为整体技术词元被标记新增")
        expect(segs.contains(where: { $0.kind == .insert && $0.text == "检测与" }), "中文短语增量应精确识别为‘检测与’")
        expect(segs.contains(where: { $0.kind == .delete && $0.text == "0x01" }), "十六进制状态码 0x01 应整体对比")
        expect(segs.contains(where: { $0.kind == .insert && $0.text == "0x02" }), "十六进制状态码 0x02 应整体对比")
    }

    // 3. Word (.docx) 章节、段落、表格与批注结构化对比测试
    static func testWordDocxParsingAndDiff() throws {
        let v1Data = try DemoGenerator.buildSampleDocx(
            paragraphs: [
                (heading: 1, text: "1 接口需求"),
                (heading: nil, text: "心跳信号周期应为 50ms。")
            ],
            tableRows: [
                ["字段", "位宽"],
                ["CRC", "8 bit"]
            ],
            comments: [
                (id: "1", author: "王工", date: "2026-12-20", text: "建议升级为 16 位 CRC")
            ]
        )

        let v2Data = try DemoGenerator.buildSampleDocx(
            paragraphs: [
                (heading: 1, text: "1 接口需求"),
                (heading: nil, text: "心跳信号周期应为 20ms。"),
                (heading: nil, text: "超时连续 3 帧判定链路失效。")
            ],
            tableRows: [
                ["字段", "位宽"],
                ["CRC", "16 bit"],
                ["SEQ", "8 bit"]
            ],
            comments: [
                (id: "1", author: "王工", date: "2026-12-21", text: "已升级为 16 位 CRC 校验")
            ]
        )

        let doc1 = try DocxParser.parse(data: v1Data)
        let doc2 = try DocxParser.parse(data: v2Data)
        let diff = DocxDiffEngine.compare(old: doc1, new: doc2)

        expect(diff.addedCount == 1, "应识别出 1 个新增段落")
        expect(diff.modifiedCount == 2, "应识别出 1 个修改段落 + 1 个修改表格")
        expect(diff.deletedCount == 0, "不应误报删除块")
        expect(diff.commentDiffs.count == 1, "应识别出 1 条批注修改")

        // 验证章节上下文绑定
        let changedItems = diff.items.filter { $0.kind.isChanged }
        expect(changedItems.allSatisfy { $0.sectionContext == "1 接口需求" }, "变更块应携带所属章节路径‘1 接口需求’")

        // 验证内嵌表格细粒度对比
        if let modTblItem = diff.items.first(where: {
            if case .modifiedTable = $0.kind { return true }
            return false
        }), case .modifiedTable(let tblDiff) = modTblItem.kind {
            expect(tblDiff.modifiedRowCount == 1, "表格中 CRC 行应识别为修改行")
            expect(tblDiff.addedRowCount == 1, "表格中 SEQ 行应识别为新增行")
        } else {
            expect(false, "未找到预期的修改表格块")
        }
    }

    // 4. Excel 智能主键对齐与中间插行/插列防错位测试
    static func testExcelPrimaryKeyRowAndColumnAlignment() throws {
        let oldData = try DemoGenerator.buildWorkbookXlsx(sheets: [(
            name: "需求清单",
            rows: [
                [SpreadsheetCell(value: "需求ID"), SpreadsheetCell(value: "描述"), SpreadsheetCell(value: "状态")],
                [SpreadsheetCell(value: "HLR-001"), SpreadsheetCell(value: "上电自检"), SpreadsheetCell(value: "草稿")],
                [SpreadsheetCell(value: "HLR-002"), SpreadsheetCell(value: "周期同步"), SpreadsheetCell(value: "通过")],
                [SpreadsheetCell(value: "HLR-003"), SpreadsheetCell(value: "故障锁存"), SpreadsheetCell(value: "通过")],
                [SpreadsheetCell(value: "HLR-004"), SpreadsheetCell(value: "掉电保护"), SpreadsheetCell(value: "通过")]
            ]
        )])

        // 在第 2 行与第 3 行之间插入 HLR-001A，同时在“描述”和“状态”之间插入一列“责任人”，并仅修改 HLR-001 的状态
        let newData = try DemoGenerator.buildWorkbookXlsx(sheets: [(
            name: "需求清单",
            rows: [
                [SpreadsheetCell(value: "需求ID"), SpreadsheetCell(value: "描述"), SpreadsheetCell(value: "责任人"), SpreadsheetCell(value: "状态")],
                [SpreadsheetCell(value: "HLR-001"), SpreadsheetCell(value: "上电自检"), SpreadsheetCell(value: ""), SpreadsheetCell(value: "通过")],
                [SpreadsheetCell(value: "HLR-001A"), SpreadsheetCell(value: "新增看门狗复位"), SpreadsheetCell(value: "张工"), SpreadsheetCell(value: "待测")],
                [SpreadsheetCell(value: "HLR-002"), SpreadsheetCell(value: "周期同步"), SpreadsheetCell(value: ""), SpreadsheetCell(value: "通过")],
                [SpreadsheetCell(value: "HLR-003"), SpreadsheetCell(value: "故障锁存"), SpreadsheetCell(value: ""), SpreadsheetCell(value: "通过")],
                [SpreadsheetCell(value: "HLR-004"), SpreadsheetCell(value: "掉电保护"), SpreadsheetCell(value: ""), SpreadsheetCell(value: "通过")]
            ]
        )])

        let oldWB = try SpreadsheetParser.parseXLSX(data: oldData)
        let newWB = try SpreadsheetParser.parseXLSX(data: newData)
        let wbDiff = SpreadsheetDiffEngine.compare(old: oldWB, new: newWB)
        let sheet = wbDiff.sheets[0]

        expect(sheet.effectiveKeyNewCol == 0, "应自动识别第 0 列（需求ID）为主键列")
        expect(sheet.addedRowCount == 1, "中间插入 HLR-001A 应仅计为 1 行新增")
        expect(sheet.deletedRowCount == 0, "中间插入行不应产生误删行")
        expect(sheet.modifiedRowCount == 1, "下方顺延的 HLR-002/003/004 不应被级联标红，仅有 HLR-001 1 行修改")
        expect(sheet.columns.contains(where: { $0.headerTitle == "责任人" && $0.status == .added }), "中间新插入的‘责任人’列应被识别为新增列")
    }

    // 5. Excel 共享公式相对偏移展开、注音过滤与公式/计算值双对比测试
    static func testExcelSharedFormulaAndDualDiff() throws {
        let translated = SpreadsheetParser.translateSharedFormula(
            "B2*$C$1+LOG10(D2)+'表 1'!A2+\"A2\"",
            dRow: 3,
            dCol: 1
        )
        expect(
            translated == "C5*$C$1+LOG10(E5)+'表 1'!B5+\"A2\"",
            "共享公式平移应正确更新相对引用并保护 $ 绝对引用、函数名 LOG10 与字符串字面量，实际为: \(translated)"
        )

        // 验证公式重算 vs 公式修改的语义区分
        let recalcDiff = SpreadsheetDiffEngine.compareSingleCell(
            id: 0,
            old: SpreadsheetCell(value: "14", formula: "=C2*D2"),
            new: SpreadsheetCell(value: "21", formula: "C2*D2")
        )
        expect(recalcDiff.kind == .formulaRecalculated, "公式未变但数值变化应分类为 .formulaRecalculated")

        let formulaOnlyDiff = SpreadsheetDiffEngine.compareSingleCell(
            id: 1,
            old: SpreadsheetCell(value: "100", formula: "=A1+B1"),
            new: SpreadsheetCell(value: "100", formula: "=ROUND(A1+B1, 2)")
        )
        expect(formulaOnlyDiff.kind == .formulaOnlyChanged, "公式变化但当前值相等应分类为 .formulaOnlyChanged")

        let bothDiff = SpreadsheetDiffEngine.compareSingleCell(
            id: 2,
            old: SpreadsheetCell(value: "44", formula: "=SUM(E2:E4)"),
            new: SpreadsheetCell(value: "54.06", formula: "=ROUND(SUM(E2:E4)*1.06,2)")
        )
        expect(bothDiff.kind == .formulaAndValueChanged, "公式与值同时变化应分类为 .formulaAndValueChanged")
    }

    // 6. Windows Excel 中文 GB18030 CSV 解析测试
    static func testCSVGB18030EncodingSupport() throws {
        let csvText = "编号,模块名称,备注说明\r\nCSV-01,飞控计算机,\"含逗号,以及\"\"引号\"\"内容\"\r\nCSV-02,电源模块,正常\r\n"
        let gbEnc = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        guard let gbData = csvText.data(using: String.Encoding(rawValue: gbEnc)) else {
            expect(false, "构造 GB18030 测试字节失败")
            return
        }

        let wb = try SpreadsheetParser.parse(data: gbData, fileExtension: "csv")
        expect(wb.sheets.count == 1, "GB18030 CSV 应解析为单张工作表")
        expect(wb.sheets[0].rows.count == 3, "GB18030 CSV 应包含 3 行")
        expect(wb.sheets[0].rows[1][1].value == "飞控计算机", "GB18030 中文应无乱码解码")
        expect(wb.sheets[0].rows[1][2].value == "含逗号,以及\"引号\"内容", "RFC 4180 引号转义字段应准确解析")
    }

    // 7. Git 多版本演进、Office 锁文件忽略、无损二进制回退与 HTML 报告导出端到端测试
    static func testGitLifecycleRollbackAndLosslessBinary() throws {
        let runId = UUID().uuidString.prefix(8)
        let repoDir = URL(fileURLWithPath: "build/test_runs/repo_\(runId)")
        try DemoGenerator.createSampleRepository(at: repoDir)

        // 模拟 Word 打开时留下的 ~$ 临时锁文件，确认被完全忽略
        let lockFile = repoDir.appendingPathComponent("~$系统需求规格说明书.docx")
        try Data("lock".utf8).write(to: lockFile)

        let dirty = try GitService.workingTreeChanges(repoRoot: repoDir)
        expect(dirty.count == 1 && dirty[0].relativePath == "系统需求规格说明书.docx", "工作区应仅识别出真实修改的 docx，自动忽略 ~$ 锁文件")

        let commits = try GitService.commitHistory(repoRoot: repoDir)
        expect(commits.count == 2, "示例仓库应包含 v1.0 与 v2.0 两次提交")
        expect(commits[0].tags.contains("v2.0"), "最新提交应带有 v2.0 标签")
        expect(commits[1].tags.contains("v1.0"), "初始提交应带有 v1.0 标签")
        expect(GitService.suggestNextTag(existingTags: ["v2.0", "v1.0"]) == "v2.1", "版本号标签自动递增建议应为 v2.1")

        // 读取 v1.0 原始字节并执行回退（带回退前自动备份）
        let v1Hash = commits[1].hash
        let v1DocxOriginalBytes = try GitService.readDocumentData(
            repoRoot: repoDir,
            revision: .commit(hash: v1Hash, shortHash: commits[1].shortHash, label: "v1.0", historicalPath: nil),
            currentRelativePath: "系统需求规格说明书.docx"
        )
        expect(!v1DocxOriginalBytes.isEmpty, "v1.0 历史原件二进制读取不应为空")

        try GitService.restoreDocumentToRevision(
            repoRoot: repoDir,
            relativePath: "系统需求规格说明书.docx",
            commitHash: v1Hash,
            historicalPath: nil,
            backupUncommittedFirst: true
        )

        let restoredDiskBytes = try Data(contentsOf: repoDir.appendingPathComponent("系统需求规格说明书.docx"))
        expect(restoredDiskBytes == v1DocxOriginalBytes, "回退后的磁盘 .docx 必须与 v1.0 原始文件字节级 100% 一致")

        let commitsAfterBackup = try GitService.commitHistory(repoRoot: repoDir)
        expect(commitsAfterBackup.count == 3, "带保护的回退应先为未提交草稿创建一份备份快照提交")

        // 验证 HTML 报告导出
        let parsedV1 = try DocxParser.parse(data: v1DocxOriginalBytes)
        let v2Bytes = try GitService.readDocumentData(
            repoRoot: repoDir,
            revision: .commit(hash: commits[0].hash, shortHash: commits[0].shortHash, label: "v2.0", historicalPath: nil),
            currentRelativePath: "系统需求规格说明书.docx"
        )
        let parsedV2 = try DocxParser.parse(data: v2Bytes)
        let wordDiff = DocxDiffEngine.compare(old: parsedV1, new: parsedV2)
        let html = HTMLReportExporter.exportWordReport(
            fileName: "系统需求规格说明书.docx",
            baseLabel: "v1.0",
            targetLabel: "v2.0",
            diff: wordDiff,
            onlyChanges: true
        )
        expect(html.contains("<del>50ms</del>") && html.contains("<ins>20ms</ins>"), "导出的 HTML 报告应包含精确内联红绿增删标记")

        // 使用系统废纸篓进行可恢复清理测试目录
        var trashedURL: NSURL?
        try? FileManager.default.trashItem(at: repoDir, resultingItemURL: &trashedURL)
    }

    // 8. GitHub 自动更新版本号语义比较与 SHA-256 清单解析测试
    static func testUpdaterVersionAndChecksumVerification() throws {
        expect(Updater.isNewer(remote: "v1.0.1", than: "1.0.0"), "v1.0.1 应判定为高于 1.0.0")
        expect(Updater.isNewer(remote: "1.2.0", than: "v1.1.9"), "1.2.0 应判定为高于 v1.1.9")
        expect(!Updater.isNewer(remote: "v1.0.0", than: "1.0.0"), "相同版本号不应误判为有新版本")
        expect(!Updater.isNewer(remote: "v0.9.5", than: "1.0.0"), "旧版本号不应误判为有新版本")

        let sampleHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let sumsText = """
        \(sampleHash)  DocTrack-v1.0.0-macOS-universal.zip
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *OtherAsset.zip
        """
        let parsed = Updater.parseSHA256(from: sumsText, fileName: "DocTrack-v1.0.0-macOS-universal.zip")
        expect(parsed == sampleHash, "应准确解析 SHA256SUMS.txt 中对应发布包的哈希值")
        let parsedStar = Updater.parseSHA256(from: sumsText, fileName: "OtherAsset.zip")
        expect(parsedStar == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "应兼容带 * 二进制标记的 shasum 行")
        expect(Updater.parseSHA256(from: sumsText, fileName: "Missing.zip") == nil, "不存在的文件名应返回 nil")
    }

    // 9. FSEvents APFS /System/Volumes/Data 路径剥离与 NFD 中文路径归一化测试
    static func testSnapshotWatcherAPFSAndUnicodeNormalization() throws {
        let nfcRoot = SnapshotWatcher.normalizeCanonicalPath("/Users/jinhui/Documents/DocTrack示例文档库")
        // 模拟 macOS FSEvents 回调传来的 /System/Volumes/Data 前缀 + NFD 分解态编码路径
        let nfdAPFSEvent = "/System/Volumes/Data/Users/jinhui/Documents/DocTrack示例文档库/系统需求规格说明书.docx".decomposedStringWithCanonicalMapping
        let parsed = SnapshotWatcher.extractRelativeDocumentPath(eventPath: nfdAPFSEvent, normalizedRoot: nfcRoot)
        expect(parsed.relativePath == "系统需求规格说明书.docx", "应跨越 /System/Volumes/Data 与 NFD 编码准确提取相对路径")

        let lockEvent = "/System/Volumes/Data/Users/jinhui/Documents/DocTrack示例文档库/~$系统需求规格说明书.docx"
        let parsedLock = SnapshotWatcher.extractRelativeDocumentPath(eventPath: lockEvent, normalizedRoot: nfcRoot)
        expect(parsedLock.relativePath == nil && !parsedLock.isRootDirectoryEvent, "~$ Office 临时锁文件应被静默忽略")

        let rootSwapEvent = "/System/Volumes/Data/Users/jinhui/Documents/DocTrack示例文档库/"
        let parsedRoot = SnapshotWatcher.extractRelativeDocumentPath(eventPath: rootSwapEvent, normalizedRoot: nfcRoot)
        expect(parsedRoot.isRootDirectoryEvent, "根目录级原子重命名事件应标记为需要重扫目录")
    }
}
