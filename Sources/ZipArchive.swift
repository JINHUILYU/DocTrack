import Foundation
import zlib

public enum ZipError: LocalizedError {
    case invalidArchive(String)
    case entryNotFound(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(Int32)
    case compressionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let detail):
            return "无效的 ZIP/OOXML 文档结构：\(detail)"
        case .entryNotFound(let path):
            return "压缩包中缺少条目：\(path)"
        case .unsupportedCompression(let method):
            return "不支持的 ZIP 压缩算法（method=\(method)）"
        case .decompressionFailed(let code):
            return "ZIP 数据解压失败（zlib 错误码 \(code)）"
        case .compressionFailed(let code):
            return "ZIP 数据压缩失败（zlib 错误码 \(code)）"
        }
    }
}

public struct ZipEntryMetadata: Sendable {
    public let path: String
    public let compressionMethod: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let crc32: UInt32
    public let localHeaderOffset: UInt64
}

/// 纯 Swift + 系统 libz 内存级 ZIP 读取与构建器，用于零临时文件解析和生成 .docx / .xlsx / .xlsm。
public final class ZipArchive: @unchecked Sendable {
    private let data: Data
    public private(set) var entries: [String: ZipEntryMetadata] = [:]
    public private(set) var orderedPaths: [String] = []

    public init(data: Data) throws {
        self.data = data
        try parseCentralDirectory()
    }

    public convenience init(url: URL) throws {
        let fileData = try Data(contentsOf: url, options: [.mappedIfSafe])
        try self.init(data: fileData)
    }

    public func contains(_ path: String) -> Bool {
        entries[Self.normalizePath(path)] != nil
    }

    public func extractData(path: String) throws -> Data {
        let norm = Self.normalizePath(path)
        guard let entry = entries[norm] else {
            throw ZipError.entryNotFound(norm)
        }
        return try extract(entry: entry)
    }

    public func extractOptionalData(path: String) -> Data? {
        let norm = Self.normalizePath(path)
        guard let entry = entries[norm] else { return nil }
        return try? extract(entry: entry)
    }

    public static func normalizePath(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        while result.hasPrefix("./") {
            result.removeFirst(2)
        }
        // 处理 ../ 相对路径折叠（如 xl/worksheets/../media/image1.png）
        if result.contains("/") {
            var stack: [String] = []
            for part in result.split(separator: "/", omittingEmptySubsequences: true) {
                if part == "." {
                    continue
                } else if part == ".." {
                    if !stack.isEmpty { stack.removeLast() }
                } else {
                    stack.append(String(part))
                }
            }
            result = stack.joined(separator: "/")
        }
        return result
    }

    // MARK: - Central Directory Parsing

    private func parseCentralDirectory() throws {
        let count = data.count
        guard count >= 22 else {
            throw ZipError.invalidArchive("文件长度不足 22 字节")
        }

        // 从尾部向前搜索 End of Central Directory (0x06054b50)
        let maxComment = min(count - 22, 65535)
        var eocdOffset: Int?
        for commentLen in 0...maxComment {
            let candidate = count - 22 - commentLen
            if readUInt32LE(at: candidate) == 0x06054b50 {
                let recordedCommentLen = Int(readUInt16LE(at: candidate + 20))
                if recordedCommentLen == commentLen {
                    eocdOffset = candidate
                    break
                }
            }
        }
        // 兼容部分尾部带冗余字节的非严格工具生成的包
        if eocdOffset == nil {
            let lowerBound = max(0, count - 65557)
            for idx in stride(from: count - 22, through: lowerBound, by: -1) {
                if readUInt32LE(at: idx) == 0x06054b50 {
                    eocdOffset = idx
                    break
                }
            }
        }

        guard let eocd = eocdOffset else {
            throw ZipError.invalidArchive("未找到 ZIP 中央目录结束记录 (EOCD)")
        }

        var entryCount = UInt64(readUInt16LE(at: eocd + 10))
        var cdSize = UInt64(readUInt32LE(at: eocd + 12))
        var cdOffset = UInt64(readUInt32LE(at: eocd + 16))

        // 检查 ZIP64 EOCD Locator (0x07064b50)
        if (entryCount == 0xFFFF || cdOffset == 0xFFFFFFFF || cdSize == 0xFFFFFFFF),
           eocd >= 20,
           readUInt32LE(at: eocd - 20) == 0x07064b50 {
            let zip64EocdOffset = Int(readUInt64LE(at: eocd - 12))
            if zip64EocdOffset >= 0,
               zip64EocdOffset + 56 <= count,
               readUInt32LE(at: zip64EocdOffset) == 0x06064b50 {
                entryCount = readUInt64LE(at: zip64EocdOffset + 32)
                cdSize = readUInt64LE(at: zip64EocdOffset + 40)
                cdOffset = readUInt64LE(at: zip64EocdOffset + 48)
            }
        }

        guard cdOffset <= UInt64(count) else {
            throw ZipError.invalidArchive("中央目录偏移越界")
        }

        var cursor = Int(cdOffset)
        let cdEnd = min(count, cursor + Int(min(cdSize, UInt64(count - cursor))))
        var parsedEntries: UInt64 = 0

        while cursor + 46 <= count && (parsedEntries < entryCount || cursor < cdEnd) {
            let sig = readUInt32LE(at: cursor)
            if sig != 0x02014b50 {
                break
            }

            let method = readUInt16LE(at: cursor + 10)
            let crc = readUInt32LE(at: cursor + 16)
            var compSize = UInt64(readUInt32LE(at: cursor + 20))
            var uncompSize = UInt64(readUInt32LE(at: cursor + 24))
            let nameLen = Int(readUInt16LE(at: cursor + 28))
            let extraLen = Int(readUInt16LE(at: cursor + 30))
            let commentLen = Int(readUInt16LE(at: cursor + 32))
            var localOffset = UInt64(readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextCursor = extraStart + extraLen + commentLen
            guard nextCursor <= count else {
                throw ZipError.invalidArchive("中央目录条目越界")
            }

            let nameData = data.subdata(in: nameStart..<extraStart)
            let rawName = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            let normName = Self.normalizePath(rawName)

            // 解析 ZIP64 Extra Field (0x0001)
            if uncompSize == 0xFFFFFFFF || compSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                var eCursor = extraStart
                let eEnd = extraStart + extraLen
                while eCursor + 4 <= eEnd {
                    let headerId = readUInt16LE(at: eCursor)
                    let blockSize = Int(readUInt16LE(at: eCursor + 2))
                    var fieldCursor = eCursor + 4
                    let fieldEnd = min(eEnd, fieldCursor + blockSize)
                    if headerId == 0x0001 {
                        if uncompSize == 0xFFFFFFFF && fieldCursor + 8 <= fieldEnd {
                            uncompSize = readUInt64LE(at: fieldCursor)
                            fieldCursor += 8
                        }
                        if compSize == 0xFFFFFFFF && fieldCursor + 8 <= fieldEnd {
                            compSize = readUInt64LE(at: fieldCursor)
                            fieldCursor += 8
                        }
                        if localOffset == 0xFFFFFFFF && fieldCursor + 8 <= fieldEnd {
                            localOffset = readUInt64LE(at: fieldCursor)
                            fieldCursor += 8
                        }
                        break
                    }
                    eCursor += 4 + blockSize
                }
            }

            if !normName.isEmpty && !rawName.hasSuffix("/") {
                let meta = ZipEntryMetadata(
                    path: normName,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    crc32: crc,
                    localHeaderOffset: localOffset
                )
                if entries[normName] == nil {
                    orderedPaths.append(normName)
                }
                entries[normName] = meta
            }

            cursor = nextCursor
            parsedEntries += 1
        }
    }

    private func extract(entry: ZipEntryMetadata) throws -> Data {
        let localOffset = Int(entry.localHeaderOffset)
        guard localOffset >= 0, localOffset + 30 <= data.count else {
            throw ZipError.invalidArchive("本地文件头偏移越界：\(entry.path)")
        }
        guard readUInt32LE(at: localOffset) == 0x04034b50 else {
            throw ZipError.invalidArchive("本地文件头签名不匹配：\(entry.path)")
        }

        let localNameLen = Int(readUInt16LE(at: localOffset + 26))
        let localExtraLen = Int(readUInt16LE(at: localOffset + 28))
        let payloadStart = localOffset + 30 + localNameLen + localExtraLen
        let compLen = Int(entry.compressedSize)
        let payloadEnd = payloadStart + compLen

        guard payloadStart >= 0, payloadEnd <= data.count else {
            throw ZipError.invalidArchive("条目负载越界：\(entry.path)")
        }

        if compLen == 0 && entry.uncompressedSize == 0 {
            return Data()
        }

        let slice = data.subdata(in: payloadStart..<payloadEnd)
        switch entry.compressionMethod {
        case 0:
            return slice
        case 8:
            return try Self.inflateRawDeflate(slice, expectedSize: Int(entry.uncompressedSize))
        default:
            throw ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    // MARK: - zlib Raw Deflate / Inflate

    public static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty {
            return Data()
        }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZipError.decompressionFailed(initStatus)
        }
        defer {
            inflateEnd(&stream)
        }

        let chunkSize = max(expectedSize > 0 ? expectedSize : 16384, 4096)
        var output = Data(capacity: chunkSize)
        var buffer = [UInt8](repeating: 0, count: min(max(chunkSize, 16384), 262144))

        try compressed.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(compressed.count)

            while true {
                let bufCount = buffer.count
                let status: Int32 = buffer.withUnsafeMutableBytes { outRaw in
                    let outPtr = outRaw.bindMemory(to: Bytef.self).baseAddress!
                    stream.next_out = outPtr
                    stream.avail_out = uInt(bufCount)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = bufCount - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }

                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    if status == Z_BUF_ERROR && stream.avail_in == 0 {
                        break
                    }
                    throw ZipError.decompressionFailed(status)
                }
            }
        }
        return output
    }

    public static func deflateRaw(_ plain: Data) throws -> Data {
        if plain.isEmpty {
            return Data()
        }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZipError.compressionFailed(initStatus)
        }
        defer {
            deflateEnd(&stream)
        }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)

        try plain.withUnsafeBytes { rawIn in
            guard let baseIn = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseIn)
            stream.avail_in = uInt(plain.count)

            while true {
                let bufCount = buffer.count
                let status: Int32 = buffer.withUnsafeMutableBytes { rawOut in
                    let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress!
                    stream.next_out = outPtr
                    stream.avail_out = uInt(bufCount)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = bufCount - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    throw ZipError.compressionFailed(status)
                }
            }
        }
        return output
    }

    // MARK: - ZIP Writer (用于生成标准 OOXML 示例文档与自动化测试固件)

    public static func createArchive(entries: [(path: String, data: Data)]) throws -> Data {
        var out = Data()
        struct WrittenRecord {
            let pathData: Data
            let method: UInt16
            let crc: UInt32
            let compSize: UInt32
            let uncompSize: UInt32
            let localOffset: UInt32
        }
        var records: [WrittenRecord] = []

        for item in entries {
            let normPath = normalizePath(item.path)
            let pathData = Data(normPath.utf8)
            let uncomp = item.data
            let crc: UInt32 = uncomp.withUnsafeBytes { raw in
                guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else {
                    return UInt32(zlib.crc32(0, nil, 0))
                }
                return UInt32(zlib.crc32(0, ptr, uInt(uncomp.count)))
            }

            let method: UInt16
            let payload: Data
            if uncomp.isEmpty {
                method = 0
                payload = Data()
            } else {
                let compressed = try deflateRaw(uncomp)
                if compressed.count < uncomp.count {
                    method = 8
                    payload = compressed
                } else {
                    method = 0
                    payload = uncomp
                }
            }

            let localOffset = UInt32(out.count)
            // Local file header (0x04034b50)
            out.appendUInt32LE(0x04034b50)
            out.appendUInt16LE(20)            // version needed (2.0)
            out.appendUInt16LE(0x0800)        // UTF-8 filename flag
            out.appendUInt16LE(method)
            out.appendUInt16LE(0)             // mod time
            out.appendUInt16LE(0x5997)        // mod date
            out.appendUInt32LE(crc)
            out.appendUInt32LE(UInt32(payload.count))
            out.appendUInt32LE(UInt32(uncomp.count))
            out.appendUInt16LE(UInt16(pathData.count))
            out.appendUInt16LE(0)             // extra len
            out.append(pathData)
            out.append(payload)

            records.append(WrittenRecord(
                pathData: pathData,
                method: method,
                crc: crc,
                compSize: UInt32(payload.count),
                uncompSize: UInt32(uncomp.count),
                localOffset: localOffset
            ))
        }

        let cdStart = UInt32(out.count)
        for rec in records {
            out.appendUInt32LE(0x02014b50)
            out.appendUInt16LE(20)            // version made by
            out.appendUInt16LE(20)            // version needed
            out.appendUInt16LE(0x0800)        // UTF-8 flag
            out.appendUInt16LE(rec.method)
            out.appendUInt16LE(0)
            out.appendUInt16LE(0x5997)
            out.appendUInt32LE(rec.crc)
            out.appendUInt32LE(rec.compSize)
            out.appendUInt32LE(rec.uncompSize)
            out.appendUInt16LE(UInt16(rec.pathData.count))
            out.appendUInt16LE(0)             // extra len
            out.appendUInt16LE(0)             // comment len
            out.appendUInt16LE(0)             // disk number
            out.appendUInt16LE(0)             // internal attrs
            out.appendUInt32LE(0)             // external attrs
            out.appendUInt32LE(rec.localOffset)
            out.append(rec.pathData)
        }

        let cdSize = UInt32(out.count) - cdStart
        // End of Central Directory (0x06054b50)
        out.appendUInt32LE(0x06054b50)
        out.appendUInt16LE(0)
        out.appendUInt16LE(0)
        out.appendUInt16LE(UInt16(records.count))
        out.appendUInt16LE(UInt16(records.count))
        out.appendUInt32LE(cdSize)
        out.appendUInt32LE(cdStart)
        out.appendUInt16LE(0)

        return out
    }

    // MARK: - Little Endian Helpers

    private func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func readUInt64LE(at offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for idx in 0..<8 {
            result |= UInt64(data[offset + idx]) << (UInt64(idx) * 8)
        }
        return result
    }
}

extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
