import Foundation

extension KeyedDecodingContainer {
    /// A missing or unreadable field takes its default, so one bad value never costs the whole file.
    func tolerant<Value: Decodable>(_ key: Key, _ fallback: Value) -> Value {
        (try? decode(Value.self, forKey: key)) ?? fallback
    }

    /// Reads what it can of a list, skipping entries a newer or older version wrote differently.
    func tolerantList<Value: Decodable>(_ key: Key) -> [Value] {
        ((try? decode([Lenient<Value>].self, forKey: key)) ?? []).compactMap(\.value)
    }
}

private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
