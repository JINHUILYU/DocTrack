import Foundation

/// 标准 OOXML (.docx / .xlsx) 文档构建器与多版本演进示例库生成器
public enum DemoGenerator {

    // MARK: - Create Full Multi-Version Sample Repository

    public static func createSampleRepository(at targetDirectory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        try GitService.initializeRepository(at: targetDirectory)

        let docxURL = targetDirectory.appendingPathComponent("系统需求规格说明书.docx")
        let xlsxURL = targetDirectory.appendingPathComponent("需求与预算跟踪表.xlsx")

        // ================= 版本 v1.0（初始基线） =================
        let docxV1 = try buildSampleDocx(
            paragraphs: [
                (heading: 1, text: "1 系统概述"),
                (heading: nil, text: "本规格说明书规定双通道监控计算单元的软件功能需求、接口约束与故障隔离指标。"),
                (heading: 1, text: "2 功能与性能需求"),
                (heading: 2, text: "2.1 故障检测与隔离"),
                (heading: nil, text: "[REQ-001] 监控通道应在 50ms 内完成跨域心跳超时故障隔离，并上报状态码 0x01。"),
                (heading: nil, text: "[REQ-002] 指令通道与监控通道应以 100Hz 周期交换离散健康状态字。")
            ],
            tableRows: [
                ["信号名称", "方向", "更新周期", "有效范围"],
                ["CMD_HEARTBEAT", "指令 → 监控", "10 ms", "0 ~ 255 循环计数"],
                ["MON_TRIP_FLAG", "监控 → 硬件锁存", "50 ms", "0x00 正常 / 0x01 切断"]
            ],
            comments: [
                (id: "1", author: "张工（系统组）", date: "2026-12-20T10:00:00Z", text: "请核实 50ms 切断阈值是否满足执行机构动态响应裕度。")
            ]
        )
        try docxV1.write(to: docxURL, options: .atomic)

        let xlsxV1 = try buildSampleXlsx(
            reqRows: [
                ["需求ID", "所属模块", "需求描述", "优先级", "验证状态"],
                ["REQ-001", "监控管理", "监控通道 50ms 内完成故障隔离", "高", "待评审"],
                ["REQ-002", "交叉链路", "双通道 100Hz 周期同步健康状态字", "高", "已通过"],
                ["REQ-003", "日志记录", "非易失存储器记录最近 128 条故障事件", "中", "编写中"],
                ["REQ-004", "上电自检", "冷启动后 500ms 内完成 RAM 与 CRC 自检", "高", "已通过"]
            ],
            budgetRows: [
                [
                    SpreadsheetCell(value: "科目编码"),
                    SpreadsheetCell(value: "研制项目"),
                    SpreadsheetCell(value: "数量"),
                    SpreadsheetCell(value: "单价（万元）"),
                    SpreadsheetCell(value: "小计（万元）")
                ],
                [
                    SpreadsheetCell(value: "BDG-01"),
                    SpreadsheetCell(value: "主控处理板卡打样"),
                    SpreadsheetCell(value: "4"),
                    SpreadsheetCell(value: "3.5"),
                    SpreadsheetCell(value: "14", formula: "C2*D2")
                ],
                [
                    SpreadsheetCell(value: "BDG-02"),
                    SpreadsheetCell(value: "半实物故障注入台架"),
                    SpreadsheetCell(value: "1"),
                    SpreadsheetCell(value: "18"),
                    SpreadsheetCell(value: "18", formula: "C3*D3")
                ],
                [
                    SpreadsheetCell(value: "BDG-03"),
                    SpreadsheetCell(value: "环境应力筛选试验"),
                    SpreadsheetCell(value: "2"),
                    SpreadsheetCell(value: "6"),
                    SpreadsheetCell(value: "12", formula: "C4*D4")
                ],
                [
                    SpreadsheetCell(value: "TOTAL"),
                    SpreadsheetCell(value: "预算合计"),
                    SpreadsheetCell(value: ""),
                    SpreadsheetCell(value: ""),
                    SpreadsheetCell(value: "44", formula: "SUM(E2:E4)")
                ]
            ]
        )
        try xlsxV1.write(to: xlsxURL, options: .atomic)

        _ = try GitService.commitDocuments(
            repoRoot: targetDirectory,
            relativePaths: ["系统需求规格说明书.docx", "需求与预算跟踪表.xlsx"],
            message: "发布初始基线文档（需求规格与预算跟踪表）",
            tagName: "v1.0"
        )

        // ================= 版本 v2.0（评审修订版） =================
        let docxV2 = try buildSampleDocx(
            paragraphs: [
                (heading: 1, text: "1 系统概述"),
                (heading: nil, text: "本规格说明书规定双通道监控计算单元的软件功能需求、接口约束与故障隔离指标。"),
                (heading: 1, text: "2 功能与性能需求"),
                (heading: 2, text: "2.1 故障检测与隔离"),
                (heading: nil, text: "[REQ-001] 监控通道应在 20ms 内完成跨域心跳超时故障检测与隔离，并上报状态码 0x02。"),
                (heading: nil, text: "[REQ-001A] 故障隔离触发后，监控通道应持续锁存切断信号直至系统断电复位。"),
                (heading: nil, text: "[REQ-002] 指令通道与监控通道应以 100Hz 周期交换离散健康状态字。")
            ],
            tableRows: [
                ["信号名称", "方向", "更新周期", "有效范围"],
                ["CMD_HEARTBEAT", "指令 → 监控", "10 ms", "0 ~ 255 循环计数"],
                ["MON_TRIP_FLAG", "监控 → 硬件锁存", "20 ms", "0x00 正常 / 0x02 锁存切断"],
                ["MON_LATCH_RST", "维护总线 → 监控", "非周期事件", "仅地面维护模式有效"]
            ],
            comments: [
                (id: "1", author: "张工（系统组）", date: "2026-12-21T14:30:00Z", text: "已按联试评审结论将隔离阈值收紧至 20ms，并增加断电复位锁存要求。")
            ]
        )
        try docxV2.write(to: docxURL, options: .atomic)

        // 注意：在 REQ-001 与 REQ-002 之间插入了 REQ-001A（使得下方所有行号整体顺延 +1），用于验证智能主键对齐不产生级联误报
        let xlsxV2 = try buildSampleXlsx(
            reqRows: [
                ["需求ID", "所属模块", "需求描述", "优先级", "验证状态"],
                ["REQ-001", "监控管理", "监控通道 20ms 内完成故障检测与隔离", "高", "已通过"],
                ["REQ-001A", "监控管理", "隔离后持续硬件锁存直至断电复位", "高", "新增待测"],
                ["REQ-002", "交叉链路", "双通道 100Hz 周期同步健康状态字", "高", "已通过"],
                ["REQ-003", "日志记录", "非易失存储器记录最近 256 条故障事件", "中", "已通过"],
                ["REQ-004", "上电自检", "冷启动后 500ms 内完成 RAM 与 CRC 自检", "高", "已通过"]
            ],
            budgetRows: [
                [
                    SpreadsheetCell(value: "科目编码"),
                    SpreadsheetCell(value: "研制项目"),
                    SpreadsheetCell(value: "数量"),
                    SpreadsheetCell(value: "单价（万元）"),
                    SpreadsheetCell(value: "小计（万元）")
                ],
                [
                    SpreadsheetCell(value: "BDG-01"),
                    SpreadsheetCell(value: "主控处理板卡打样"),
                    SpreadsheetCell(value: "6"),
                    SpreadsheetCell(value: "3.5"),
                    SpreadsheetCell(value: "21", formula: "C2*D2") // 公式未变，因数量 4->6 触发计算值重算 14->21
                ],
                [
                    SpreadsheetCell(value: "BDG-02"),
                    SpreadsheetCell(value: "半实物故障注入台架"),
                    SpreadsheetCell(value: "1"),
                    SpreadsheetCell(value: "18"),
                    SpreadsheetCell(value: "18", formula: "C3*D3")
                ],
                [
                    SpreadsheetCell(value: "BDG-03"),
                    SpreadsheetCell(value: "环境应力筛选试验"),
                    SpreadsheetCell(value: "2"),
                    SpreadsheetCell(value: "6"),
                    SpreadsheetCell(value: "12", formula: "C4*D4")
                ],
                [
                    SpreadsheetCell(value: "TOTAL"),
                    SpreadsheetCell(value: "预算合计（含 6% 税费预留）"),
                    SpreadsheetCell(value: ""),
                    SpreadsheetCell(value: ""),
                    SpreadsheetCell(value: "54.06", formula: "ROUND(SUM(E2:E4)*1.06,2)") // 公式与计算值双变更
                ]
            ]
        )
        try xlsxV2.write(to: xlsxURL, options: .atomic)

        _ = try GitService.commitDocuments(
            repoRoot: targetDirectory,
            relativePaths: ["系统需求规格说明书.docx", "需求与预算跟踪表.xlsx"],
            message: "评审修订：收紧故障隔离阈值至 20ms、插入锁存需求并更新含税预算公式",
            tagName: "v2.0"
        )

        // ================= 工作区未提交草稿（供打开即体验“待提交”对比） =================
        let docxDraft = try buildSampleDocx(
            paragraphs: [
                (heading: 1, text: "1 系统概述"),
                (heading: nil, text: "本规格说明书规定双通道监控计算单元的软件功能需求、接口约束与故障隔离指标。"),
                (heading: 1, text: "2 功能与性能需求"),
                (heading: 2, text: "2.1 故障检测与隔离"),
                (heading: nil, text: "[REQ-001] 监控通道应在 20ms 内完成跨域心跳超时故障检测与隔离，并上报状态码 0x02。"),
                (heading: nil, text: "[REQ-001A] 故障隔离触发后，监控通道应持续锁存切断信号直至系统断电复位。"),
                (heading: nil, text: "[REQ-002] 指令通道与监控通道应以 200Hz 周期交换离散健康状态字，并附带 CRC-16 校验。")
            ],
            tableRows: [
                ["信号名称", "方向", "更新周期", "有效范围"],
                ["CMD_HEARTBEAT", "指令 → 监控", "5 ms", "0 ~ 255 循环计数（含 CRC-16）"],
                ["MON_TRIP_FLAG", "监控 → 硬件锁存", "20 ms", "0x00 正常 / 0x02 锁存切断"],
                ["MON_LATCH_RST", "维护总线 → 监控", "非周期事件", "仅地面维护模式有效"]
            ],
            comments: [
                (id: "1", author: "张工（系统组）", date: "2026-12-21T14:30:00Z", text: "已按联试评审结论将隔离阈值收紧至 20ms，并增加断电复位锁存要求。"),
                (id: "2", author: "李工（软件组）", date: "2026-12-23T19:40:00Z", text: "拟将交叉链路同步频率提升至 200Hz，待提交 v2.1 版本确认。")
            ]
        )
        try docxDraft.write(to: docxURL, options: .atomic)
    }

    // MARK: - Valid OOXML .docx Builder

    public static func buildSampleDocx(
        paragraphs: [(heading: Int?, text: String)],
        tableRows: [[String]] = [],
        comments: [(id: String, author: String, date: String, text: String)] = []
    ) throws -> Data {
        let hasComments = !comments.isEmpty

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
          \(hasComments ? "<Override PartName=\"/word/comments.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml\"/>" : "")
        </Types>
        """

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """

        let docRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          \(hasComments ? "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments\" Target=\"comments.xml\"/>" : "")
        </Relationships>
        """

        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="1">
            <w:name w:val="heading 1"/>
            <w:pPr><w:outlineLvl w:val="0"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="2">
            <w:name w:val="heading 2"/>
            <w:pPr><w:outlineLvl w:val="1"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="3">
            <w:name w:val="heading 3"/>
            <w:pPr><w:outlineLvl w:val="2"/></w:pPr>
          </w:style>
        </w:styles>
        """

        var bodyXML = ""
        for p in paragraphs {
            let pPr: String
            if let h = p.heading, (1...3).contains(h) {
                pPr = "<w:pPr><w:pStyle w:val=\"\(h)\"/></w:pPr>"
            } else {
                pPr = ""
            }
            bodyXML += "<w:p>\(pPr)<w:r><w:t xml:space=\"preserve\">\(XMLHelpers.xmlEscaped(p.text))</w:t></w:r></w:p>\n"
        }

        if !tableRows.isEmpty {
            bodyXML += "<w:tbl>"
            for row in tableRows {
                bodyXML += "<w:tr>"
                for cell in row {
                    bodyXML += "<w:tc><w:p><w:r><w:t xml:space=\"preserve\">\(XMLHelpers.xmlEscaped(cell))</w:t></w:r></w:p></w:tc>"
                }
                bodyXML += "</w:tr>"
            }
            bodyXML += "</w:tbl>\n"
        }

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:body>
            \(bodyXML)
          </w:body>
        </w:document>
        """

        var entries: [(path: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("word/_rels/document.xml.rels", Data(docRels.utf8)),
            ("word/styles.xml", Data(stylesXML.utf8)),
            ("word/document.xml", Data(documentXML.utf8))
        ]

        if hasComments {
            var cBody = ""
            for c in comments {
                cBody += """
                <w:comment w:id="\(XMLHelpers.xmlEscaped(c.id))" w:author="\(XMLHelpers.xmlEscaped(c.author))" w:date="\(XMLHelpers.xmlEscaped(c.date))">
                  <w:p><w:r><w:t xml:space="preserve">\(XMLHelpers.xmlEscaped(c.text))</w:t></w:r></w:p>
                </w:comment>
                """
            }
            let commentsXML = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:comments xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
              \(cBody)
            </w:comments>
            """
            entries.append(("word/comments.xml", Data(commentsXML.utf8)))
        }

        return try ZipArchive.createArchive(entries: entries)
    }

    // MARK: - Valid OOXML .xlsx Builder

    public static func buildSampleXlsx(
        reqRows: [[String]],
        budgetRows: [[SpreadsheetCell]]
    ) throws -> Data {
        let reqCells = reqRows.map { row in row.map { SpreadsheetCell(value: $0) } }
        return try buildWorkbookXlsx(sheets: [
            (name: "需求跟踪表", rows: reqCells),
            (name: "研发预算核算", rows: budgetRows)
        ])
    }

    public static func buildWorkbookXlsx(
        sheets: [(name: String, rows: [[SpreadsheetCell]])]
    ) throws -> Data {
        var sheetOverrides = ""
        var wbSheetsXML = ""
        var wbRelsXML = ""
        var entries: [(path: String, data: Data)] = []

        var sharedStrings: [String] = []
        var sharedStringIndex: [String: Int] = [:]

        func internString(_ s: String) -> Int {
            if let idx = sharedStringIndex[s] { return idx }
            let next = sharedStrings.count
            sharedStrings.append(s)
            sharedStringIndex[s] = next
            return next
        }

        for (i, sheet) in sheets.enumerated() {
            let num = i + 1
            sheetOverrides += "<Override PartName=\"/xl/worksheets/sheet\(num).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>\n"
            wbSheetsXML += "<sheet name=\"\(XMLHelpers.xmlEscaped(sheet.name))\" sheetId=\"\(num)\" r:id=\"rId\(num)\"/>\n"
            wbRelsXML += "<Relationship Id=\"rId\(num)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(num).xml\"/>\n"

            var rowsXML = ""
            for (rIdx, row) in sheet.rows.enumerated() {
                let r1 = rIdx + 1
                rowsXML += "<row r=\"\(r1)\">"
                for (cIdx, cell) in row.enumerated() {
                    if cell.isEmpty { continue }
                    let ref = "\(SpreadsheetParser.columnIndexToLetters(cIdx))\(r1)"
                    let rawFormula = cell.formula.map { f in
                        f.hasPrefix("=") ? String(f.dropFirst()) : f
                    }

                    if let f = rawFormula {
                        if Double(cell.value) != nil || cell.value.isEmpty {
                            let vTag = cell.value.isEmpty ? "" : "<v>\(XMLHelpers.xmlEscaped(cell.value))</v>"
                            rowsXML += "<c r=\"\(ref)\"><f>\(XMLHelpers.xmlEscaped(f))</f>\(vTag)</c>"
                        } else {
                            rowsXML += "<c r=\"\(ref)\" t=\"str\"><f>\(XMLHelpers.xmlEscaped(f))</f><v>\(XMLHelpers.xmlEscaped(cell.value))</v></c>"
                        }
                    } else if let numVal = Double(cell.value),
                              cell.value.trimmingCharacters(in: .whitespaces) == cell.value,
                              !cell.value.hasPrefix("0") || cell.value == "0" || cell.value.hasPrefix("0.") {
                        _ = numVal
                        rowsXML += "<c r=\"\(ref)\"><v>\(XMLHelpers.xmlEscaped(cell.value))</v></c>"
                    } else {
                        let sIdx = internString(cell.value)
                        rowsXML += "<c r=\"\(ref)\" t=\"s\"><v>\(sIdx)</v></c>"
                    }
                }
                rowsXML += "</row>\n"
            }

            let wsXML = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheetData>
                \(rowsXML)
              </sheetData>
            </worksheet>
            """
            entries.append(("xl/worksheets/sheet\(num).xml", Data(wsXML.utf8)))
        }

        let sstId = sheets.count + 1
        wbRelsXML += "<Relationship Id=\"rId\(sstId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/>\n"

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
          \(sheetOverrides)
        </Types>
        """

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """

        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                  xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
            \(wbSheetsXML)
          </sheets>
        </workbook>
        """

        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          \(wbRelsXML)
        </Relationships>
        """

        var sstItems = ""
        for s in sharedStrings {
            sstItems += "<si><t xml:space=\"preserve\">\(XMLHelpers.xmlEscaped(s))</t></si>"
        }
        let sstXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(sharedStrings.count)" uniqueCount="\(sharedStrings.count)">
          \(sstItems)
        </sst>
        """

        entries.insert(contentsOf: [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbookXML.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/sharedStrings.xml", Data(sstXML.utf8))
        ], at: 0)

        return try ZipArchive.createArchive(entries: entries)
    }
}
