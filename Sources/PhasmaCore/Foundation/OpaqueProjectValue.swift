import Foundation

/// Codable storage for fields from a newer project format that this version cannot interpret.
indirect enum OpaqueProjectValue: Codable, Hashable, Sendable {
    case null, bool(Bool), signed(Int64), unsigned(UInt64), number(Double), string(String)
    case array([Self]), object([String: Self])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .signed(value) }
        else if let value = try? container.decode(UInt64.self) { self = .unsigned(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([Self].self) { self = .array(value) }
        else { self = .object(try container.decode([String: Self].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .signed(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension Decoder {
    func extraFields<K: CodingKey>(excluding _: K.Type) throws -> [String: OpaqueProjectValue] {
        let fields = try container(keyedBy: AnyCodingKey.self)
        var result: [String: OpaqueProjectValue] = [:]
        for key in fields.allKeys where K(stringValue: key.stringValue) == nil {
            result[key.stringValue] = try fields.decode(OpaqueProjectValue.self, forKey: key)
        }
        return result
    }
}

extension Encoder {
    func encodeExtraFields(_ fields: [String: OpaqueProjectValue]) throws {
        guard !fields.isEmpty else { return }
        var container = container(keyedBy: AnyCodingKey.self)
        for (key, value) in fields { try container.encode(value, forKey: AnyCodingKey(stringValue: key)) }
    }
}
