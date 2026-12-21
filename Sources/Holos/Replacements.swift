import Foundation

/// Одне правило заміни: як модель пише фразу → як її треба писати. Порожнє `to` прибирає фразу.
struct ReplacementRule: Codable, Hashable, Identifiable {
    var id = UUID()
    var from: String
    var to: String
}

/// Заміни в уже розпізнаному тексті — для слів, які whisper пише не так навіть із підказкою.
/// Сама модель про них не знає: Holos шукає фрази в її результаті й замінює.
/// Регістр у `from` не важить; замінюється лише ціле слово чи фраза, не шматок слова.
/// «*» у `from` — будь-які літери: «страйп*» → Stripe замінює й «страйпі», і «страйпом».
/// `to` вставляється як є; порожнє — прибирає фразу разом із зайвими комами.
struct Replacements {
    /// Лише правила з непорожнім `from`
    let rules: [ReplacementRule]
    private let compiled: [(NSRegularExpression, String, ReplacementRule)]

    init(_ rules: [ReplacementRule]) {
        self.rules = rules.compactMap { rule in
            let from = rule.from.trimmingCharacters(in: .whitespaces)
            return from.isEmpty ? nil : ReplacementRule(id: rule.id, from: from, to: rule.to.trimmingCharacters(in: .whitespaces))
        }
        compiled = self.rules.compactMap { rule in
            // Самі зірочки збігалися б із порожнім місцем будь-де
            guard rule.from.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            // «*» — будь-яке закінчення чи вставка з літер: «страйп*» ловить «страйп», «страйпі», «страйпом»
            let body = rule.from.components(separatedBy: "*")
                .map { NSRegularExpression.escapedPattern(for: $0) }
                .joined(separator: "[\\p{L}\\p{M}'’ʼ]*")
            // Апостроф між літерами належить слову, а лапки навколо слова — ні.
            let left = #"(?<![\p{L}\p{M}\p{N}])(?<![\p{L}\p{M}]['’])"#
            let right = #"(?![\p{L}\p{M}\p{N}])(?!['’]\p{L})"#
            let pattern = left + body + right
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            return (regex, NSRegularExpression.escapedTemplate(for: rule.to), rule)
        }
    }

    /// Правила з тексту, по одному на рядок: «пі ейч пі шторм > PhpStorm». Для перевірки з командного
    /// рядка й перенесення старих налаштувань, де замість «>» була стрілка «→» чи «->».
    static func parse(_ text: String) -> [ReplacementRule] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            // Стрілки — першими: у «->» теж є «>»
            guard let separator = line.range(of: "→") ?? line.range(of: "->") ?? line.range(of: ">") else { return nil }
            return ReplacementRule(from: String(line[..<separator.lowerBound]), to: String(line[separator.upperBound...]))
        }
    }

    /// Правила, що спрацюють на тексті, у порядку застосування (для вікна редагування)
    func applied(to text: String) -> [ReplacementRule] {
        var result = text
        var hits: [ReplacementRule] = []
        for (regex, template, rule) in compiled {
            let range = NSRange(result.startIndex..., in: result)
            guard regex.firstMatch(in: result, range: range) != nil else { continue }
            hits.append(rule)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return hits
    }

    func apply(to text: String) -> String {
        var result = text
        var removed = false
        for (regex, template, rule) in compiled {
            let previous = result
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
            if rule.to.isEmpty && result != previous { removed = true }
        }
        if removed {
            result = Self.tidy(result, capitalized: text.first?.isUppercase == true)
        }
        return result
    }

    /// Після видалення фрази: «відкрий, ну, файл» → «відкрий, , файл» → «відкрий, файл»
    private static func tidy(_ text: String, capitalized: Bool) -> String {
        var result = text
        for (pattern, template) in [
            ("[ \\t]{2,}", " "),           // подвійні пробіли
            ("[ \\t]+([,.!?;:])", "$1"),   // пробіл перед розділовим знаком
            (",(?:[ \\t]*,)+", ","),        // кілька ком підряд
            (",[ \\t]*([.!?;:])", "$1"),    // кома перед крапкою
            ("^[\\s,;:]+", ""),             // розділові знаки на початку
        ] {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        result = result.trimmingCharacters(in: .whitespaces)
        // Лишилися самі розділові знаки — вставляти нічого
        guard result.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        // Видалили перше слово речення — велика літера переходить до наступного
        if capitalized, let first = result.first, first.isLowercase {
            result = first.uppercased() + result.dropFirst()
        }
        return result
    }
}
