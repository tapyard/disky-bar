import Foundation

/// A statement built by `DiskQuery` (T2) from a fixed template. `disky query` is read-write
/// (it can `DELETE`), so the client runs nothing but this type; the initializer is internal, so
/// only code inside DiskyKit can make one.
public struct SafeSQL: Sendable, Equatable {
    public let text: String
    init(text: String) { self.text = text }
}

/// A JSON number that DuckDB may send as a string (`SUM(...)` comes back as `"503808"`).
public struct FlexUInt64: Decodable, Sendable, Equatable {
    public let value: UInt64

    public init(value: UInt64) { self.value = value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let number = try? c.decode(UInt64.self) {
            value = number
        } else if let text = try? c.decode(String.self), let number = UInt64(text) {
            value = number
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an unsigned integer or numeric string")
        }
    }
}
