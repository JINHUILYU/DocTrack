import Foundation
import CryptoKit

public enum XMLHelpers {
    public static func parseDocument(data: Data) throws -> XMLDocument {
        // 不启用外部实体加载，确保解析任意来源 OOXML 安全
        try XMLDocument(data: data, options: [.nodePreserveWhitespace])
    }

    public static func shortSHA256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func xmlEscaped(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.count)
        for ch in string {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.append(ch)
            }
        }
        return out
    }
}

extension XMLNode {
    /// 获取忽略命名空间前缀的标签本地名称（例如 `w:p` -> `p`，`worksheet` -> `worksheet`）。
    public var ooxmlLocalName: String {
        if let local = self.localName, !local.isEmpty {
            return local
        }
        guard let raw = self.name else { return "" }
        if let colon = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: colon)...])
        }
        return raw
    }
}

extension XMLElement {
    public var childElements: [XMLElement] {
        guard let children = self.children else { return [] }
        return children.compactMap { $0 as? XMLElement }
    }

    public func children(named localName: String) -> [XMLElement] {
        childElements.filter { $0.ooxmlLocalName == localName }
    }

    public func firstChild(named localName: String) -> XMLElement? {
        childElements.first { $0.ooxmlLocalName == localName }
    }

    /// 获取忽略命名空间前缀的属性值（例如匹配 `w:val`、`r:id` 或 `val`）。
    public func attr(_ localName: String) -> String? {
        if let exact = attribute(forName: localName)?.stringValue {
            return exact
        }
        guard let attrs = attributes else { return nil }
        let suffix = ":\(localName)"
        for node in attrs {
            if node.localName == localName {
                return node.stringValue
            }
            if let rawName = node.name, (rawName == localName || rawName.hasSuffix(suffix)) {
                return node.stringValue
            }
        }
        return nil
    }
}
