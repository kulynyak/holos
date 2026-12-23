import Foundation

enum OverlayPosition: String, Codable, CaseIterable {
    case caret = "Біля тексту"
    case pointer = "Біля вказівника"
    case bottom = "Унизу екрана"
}

struct AppProfile: Codable, Equatable {
    var language = ""
    var contextual = true
    var removeFinalPeriod = false

    func format(_ text: String) -> String {
        guard removeFinalPeriod, text.hasSuffix("."), !text.hasSuffix("..") else { return text }
        return String(text.dropLast())
    }
}

enum VoiceCommands {
    // Керуємо тільки текстом цього диктування. Редактору не надсилаємо натискань клавіш.
    static func process(_ text: String) -> String {
        let pattern = #"(?i)(?<![\p{L}\p{N}])голос[,:]?\s+(новий\s+абзац|видали\s+останнє\s+слово|скасувати)(?![\p{L}\p{N}])[,.:!?]?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        var output = ""
        var start = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text), let command = Range(match.range(at: 1), in: text) else { continue }
            output += text[start..<range.lowerBound]
            while output.last == " " { output.removeLast() }
            let name = text[command].lowercased()
            if name == "скасувати" { return "" }
            if name.hasPrefix("новий") {
                if output.last == "," {
                    output.removeLast()
                    output.append(".")
                }
                if !output.isEmpty { output += "\n\n" }
            } else {
                while let last = output.last, !last.isWhitespace { output.removeLast() }
            }
            start = range.upperBound
            while start < text.endIndex, text[start] == " " { start = text.index(after: start) }
        }
        output += text[start...]
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct InsertionSpan {
    let start: Int
    let suffixLength: Int

    init?(count: Int, location: Int, length: Int) {
        guard location >= 0, location <= count, length >= 0, length <= count - location else { return nil }
        start = location
        suffixLength = count - location - length
    }

    func correctedLength(count: Int) -> Int? {
        guard count >= start, suffixLength <= count - start else { return nil }
        let length = count - start - suffixLength
        return (1...8000).contains(length) ? length : nil
    }
}

struct CorrectionMemory {
    private var previous: [String: String] = [:]

    func repeated(_ from: String, _ to: String) -> Bool { previous[from] == to }

    mutating func remember(_ changes: [EditPanel.Atom]) {
        for change in changes where !change.to.isEmpty {
            if previous.count >= 200 { previous.removeAll() }
            previous[change.from] = change.to
        }
    }
}
