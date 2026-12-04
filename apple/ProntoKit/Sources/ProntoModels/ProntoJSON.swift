import Foundation

/// JSON for the v1 bridge and disk schema. ActivityKit content state uses plain Codable.
public enum ProntoJSON {
    private static let wholeSeconds = Date.ISO8601FormatStyle()
    private static let fractionalSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if value.hasSuffix("Z") {
                let format = value.contains(".") ? fractionalSeconds : wholeSeconds
                if let date = try? format.parse(value) { return date }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a UTC RFC 3339 timestamp.")
        }
        return decoder
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractionalSeconds.format(date))
        }
        return encoder
    }
}
