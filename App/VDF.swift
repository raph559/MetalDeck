import Foundation

enum VDFError: Error {
    case truncated(at: Int)
    case unknownType(UInt8, at: Int)
    case syntax(at: Int)
}

// Valve's KeyValues, as Steam writes them in text (.vdf, .acf) and in binary (appinfo.vdf, packageinfo.vdf).
// Keys compare without case, as Steam's own reader does, so they are kept lowercased.
indirect enum VDF: Equatable {
    case object([String: VDF])
    case string(String)
    case int(Int64)
    case float(Double)

    subscript(key: String) -> VDF? {
        if case .object(let children) = self { return children[key.lowercased()] }
        return nil
    }

    func at(_ path: String...) -> VDF? {
        var node: VDF? = self
        for key in path { node = node?[key] }
        return node
    }

    var string: String? {
        switch self {
        case .string(let text): return text
        case .int(let value): return String(value)
        default: return nil
        }
    }

    var int: Int64? {
        switch self {
        case .int(let value): return value
        case .string(let text): return Int64(text.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    var object: [String: VDF]? {
        if case .object(let children) = self { return children }
        return nil
    }
}

extension VDF {
    static func text(_ data: Data) throws -> VDF {
        var reader = TextReader(bytes: [UInt8](data))
        return .object(try reader.object(closed: false))
    }

    static func binary(_ data: Data, at offset: inout Int, keys: [String]?) throws -> VDF {
        try data.withUnsafeBytes { raw in
            var reader = BinaryReader(bytes: raw.bindMemory(to: UInt8.self), offset: offset, keys: keys)
            let node = try reader.object()
            offset = reader.offset
            return node
        }
    }

    static func decode<Bytes: Collection>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        if let text = String(bytes: bytes, encoding: .utf8) { return text }
        return String(bytes: bytes, encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
    }
}

private struct TextReader {
    let bytes: [UInt8]
    var index = 0

    enum Token { case text(String), open, close }

    mutating func object(closed: Bool) throws -> [String: VDF] {
        var children: [String: VDF] = [:]
        while true {
            guard let token = try next() else {
                if closed { throw VDFError.truncated(at: index) }
                return children
            }
            switch token {
            case .close:
                if !closed { throw VDFError.syntax(at: index) }
                return children
            case .open:
                throw VDFError.syntax(at: index)
            case .text(let key):
                guard let value = try next() else { throw VDFError.truncated(at: index) }
                switch value {
                case .open: children[key.lowercased()] = .object(try object(closed: true))
                case .text(let text): children[key.lowercased()] = .string(text)
                case .close: throw VDFError.syntax(at: index)
                }
            }
        }
    }

    mutating func next() throws -> Token? {
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                index += 1
            } else if byte == 0x2F, index + 1 < bytes.count, bytes[index + 1] == 0x2F {
                while index < bytes.count, bytes[index] != 0x0A { index += 1 }
            } else if byte == 0x5B {
                // A platform condition such as [$WIN32] after a value.
                while index < bytes.count, bytes[index] != 0x5D { index += 1 }
                index += 1
            } else {
                break
            }
        }
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case 0x7B:
            index += 1
            return .open
        case 0x7D:
            index += 1
            return .close
        case 0x22:
            index += 1
            var text: [UInt8] = []
            while true {
                guard index < bytes.count else { throw VDFError.truncated(at: index) }
                let byte = bytes[index]
                index += 1
                if byte == 0x22 { break }
                if byte == 0x5C, index < bytes.count {
                    let escaped = bytes[index]
                    index += 1
                    switch escaped {
                    case 0x6E: text.append(0x0A)
                    case 0x74: text.append(0x09)
                    case 0x22, 0x5C: text.append(escaped)
                    default: text.append(contentsOf: [0x5C, escaped])
                    }
                } else {
                    text.append(byte)
                }
            }
            return .text(VDF.decode(text))
        default:
            let start = index
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x7B || byte == 0x7D
                    || byte == 0x22 { break }
                index += 1
            }
            return .text(VDF.decode(bytes[start..<index]))
        }
    }
}

private struct BinaryReader {
    let bytes: UnsafeBufferPointer<UInt8>
    var offset: Int
    let keys: [String]?

    mutating func object() throws -> VDF {
        var children: [String: VDF] = [:]
        while true {
            let type = try byte()
            if type == 8 { return .object(children) }
            let at = offset - 1
            let key = try readKey()
            switch type {
            case 0: children[key] = try object()
            case 1: children[key] = .string(try cString())
            case 2, 4, 6: children[key] = .int(Int64(Int32(bitPattern: try uint32())))
            case 3: children[key] = .float(Double(Float(bitPattern: try uint32())))
            case 7: children[key] = .int(Int64(bitPattern: try uint64()))
            case 10: children[key] = .int(Int64(bitPattern: try uint64()))
            default: throw VDFError.unknownType(type, at: at)
            }
        }
    }

    mutating func readKey() throws -> String {
        guard let keys else { return try cString().lowercased() }
        let index = Int(try uint32())
        guard index < keys.count else { throw VDFError.syntax(at: offset - 4) }
        return keys[index].lowercased()
    }

    mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw VDFError.truncated(at: offset) }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func uint32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw VDFError.truncated(at: offset) }
        var value: UInt32 = 0
        for shift in 0..<4 { value |= UInt32(bytes[offset + shift]) << (8 * shift) }
        offset += 4
        return value
    }

    mutating func uint64() throws -> UInt64 {
        let low = UInt64(try uint32())
        return low | UInt64(try uint32()) << 32
    }

    mutating func cString() throws -> String {
        let start = offset
        while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
        guard offset < bytes.count else { throw VDFError.truncated(at: start) }
        defer { offset += 1 }
        return VDF.decode(UnsafeBufferPointer(rebasing: bytes[start..<offset]))
    }
}
