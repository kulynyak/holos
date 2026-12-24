import Foundation

enum ReplacementFile {
    struct Entry: Codable {
        let from: String
        let to: String

        init(_ rule: ReplacementRule) {
            from = rule.from
            to = rule.to
        }

        var rule: ReplacementRule { ReplacementRule(from: from, to: to) }
    }

    static func encode(_ rules: [ReplacementRule]) throws -> Data {
        let rows = rules.map(Entry.init)
        try validate(rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    private static func validate(_ rows: [Entry]) throws {
        guard !rows.isEmpty, rows.allSatisfy({ $0.from.contains { $0.isLetter || $0.isNumber } }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func decode(_ data: Data) throws -> [ReplacementRule] {
        let rows = try JSONDecoder().decode([Entry].self, from: data)
        try validate(rows)
        guard let objects = try JSONSerialization.jsonObject(with: data) as? [[String: String]],
            objects.allSatisfy({ $0.count == 2 })
        else { throw CocoaError(.fileReadCorruptFile) }
        return rows.map(\.rule)
    }

    static func normalized(_ rule: ReplacementRule) -> String {
        rule.from.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func additions(_ incoming: [ReplacementRule], to current: [ReplacementRule]) -> [ReplacementRule] {
        var seen = Set(current.map(normalized))
        return incoming.filter { seen.insert(normalized($0)).inserted }
    }
}
