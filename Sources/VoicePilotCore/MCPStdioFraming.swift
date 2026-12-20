import Foundation

/// MCP stdio framing: `Content-Length: N\r\n\r\n` + JSON body.
public enum MCPStdioFraming {
    public static func encodeMessage(_ jsonData: Data) -> Data {
        let header = "Content-Length: \(jsonData.count)\r\n\r\n"
        var out = Data(header.utf8)
        out.append(jsonData)
        return out
    }

    public static func nextMessage(from buffer: inout Data) -> Data? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        guard let len = contentLength(in: headerText) else { return nil }
        let bodyStart = headerEnd.upperBound
        let need = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard need >= len else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: len)
        let body = buffer.subdata(in: bodyStart..<bodyEnd)
        buffer.removeSubrange(buffer.startIndex..<bodyEnd)
        return body
    }

    public static func contentLength(in header: String) -> Int? {
        for line in header.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "content-length", let n = Int(parts[1]) {
                return n
            }
        }
        return nil
    }
}