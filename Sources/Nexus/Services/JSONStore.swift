import Foundation

/// A tiny Codable-to-JSON file store under Application Support. Used for both
/// projects and sessions so persistence lives in one place.
struct JSONStore<Value: Codable> {
    private let url: URL

    init(_ filename: String) {
        self.url = AppSupport.directory.appendingPathComponent(filename)
    }

    func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    func save(_ value: Value) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
