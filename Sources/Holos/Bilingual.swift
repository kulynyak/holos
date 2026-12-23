import Foundation
import NaturalLanguage

/// Перевіряємо кирилицю й латиницю окремо, щоб англійські терміни
/// не змінювали оцінку мови української частини фрази.
struct Bilingual {
    private static let alphabet = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZабвгґдеєжзиіїйклмнопрстуфхцчшщьюяАБВГҐДЕЄЖЗИІЇЙКЛМНОПРСТУФХЦЧШЩЬЮЯʼ"
            .unicodeScalars)
    private let terms: Set<String>

    init(prompt: String) {
        terms = Set(prompt.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
    }

    static func forbidden(_ scalar: Unicode.Scalar) -> Bool {
        (CharacterSet.letters.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar))
            && !alphabet.contains(scalar) && scalar.value != 0x301
    }

    func needsReview(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCanonicalMapping
        if normalized.unicodeScalars.contains(where: Self.forbidden) { return true }
        var latin = [String]()
        var cyrillic = [String]()
        for word in normalized.lowercased().split(whereSeparator: { !$0.isLetter }) {
            if word.first?.isASCII == true {
                if !terms.contains(String(word)) { latin.append(String(word)) }
            } else {
                cyrillic.append(String(word))
            }
        }
        return suspect(cyrillic, expected: .ukrainian) || suspect(latin, expected: .english)
    }

    private func suspect(_ words: [String], expected: NLLanguage) -> Bool {
        // Окремі назви й короткі команди часто неможливо класифікувати надійно.
        if expected == .ukrainian, words.contains(where: ["можно", "нужно", "привет", "пожалуйста", "сейчас"].contains) {
            return true
        }
        guard words.count >= 2 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.joined(separator: " "))
        guard let language = recognizer.dominantLanguage, language != expected else { return false }
        return (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.75
    }

    func resolve(_ first: String, retry: () throws -> String) rethrows -> String {
        guard needsReview(first) else { return first }
        let second = try retry()
        return second.isEmpty || needsReview(second) ? first : second
    }
}
