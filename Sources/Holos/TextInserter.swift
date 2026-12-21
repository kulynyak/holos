import AppKit
import ApplicationServices

/// Вставляє текст в активне поле через буфер обміну й ⌘V, а потім повертає попередній вміст буфера.
enum TextInserter {
    // Менеджери буфера обміну (Raycast, Maccy, Paste…) не зберігають елементи з цим типом в історії
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    // …і з цим теж: вміст лишається в буфері, але в історію менеджерів не потрапляє
    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Скопіювати диктування в буфер обміну: лише для цього Mac (без Universal Clipboard на iPhone чи
    /// інший Mac) і без запису в історію менеджерів буфера обміну
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: concealedType)
    }

    /// Символи перед і після курсора в активному полі; nil — край поля
    struct Surroundings {
        let before: Character?
        let after: Character?
        /// Кілька символів перед курсором (до 12): за ними вирішуємо, з якої літери починати
        var window = ""
        var span: InsertionSpan?
        var suffix = ""
    }

    enum Casing { case keep, upper, lower }

    /// Після цих символів пробіл перед текстом не потрібен
    private static let openers: Set<Character> = ["(", "[", "{", "«", "„", "/"]

    private struct Insertion {
        let field: AXUIElement?
        let span: InsertionSpan?
        let text: String
        let prefix: String
        let suffix: String
    }

    private static var last: Insertion?

    static func forget() { last = nil }

    static func insert(_ text: String, contextual: Bool = true) {
        guard !text.isEmpty else { return }
        let field = focusedField(timeout: 0.2)
        if let field, attribute(field, kAXSubroleAttribute) as String? == kAXSecureTextFieldSubrole {
            forget()
            paste(text)
            return
        }
        let around = field.flatMap(surroundings)
        let output = contextual ? prepared(text, around: around) : text
        last = Insertion(field: field, span: around?.span, text: output, prefix: around?.window ?? "", suffix: around?.suffix ?? "")
        paste(output)
    }

    /// Лише на явну команду. Виділення має пріоритет для редакторів без координат.
    static func correction() -> (original: String, corrected: String)? {
        guard let last, let field = focusedField(timeout: 0.15),
            attribute(field, kAXSubroleAttribute) as String? != kAXSecureTextFieldSubrole
        else { return nil }
        let text: String
        if let selected: String = attribute(field, kAXSelectedTextAttribute), !selected.isEmpty {
            guard selected.utf16.count <= 8000 else { return nil }
            text = selected
        } else if let selection: AXValue = attribute(field, kAXSelectedTextRangeAttribute),
            let selected = selectedRange(selection), selected.length > 0
        {
            guard selected.length <= 8000, let value = string(in: field, location: selected.location, length: selected.length) else { return nil }
            text = value
        } else {
            guard let original = last.field, CFEqual(field, original), let span = last.span,
                let count: Int = attribute(field, kAXNumberOfCharactersAttribute),
                let length = span.correctedLength(count: count),
                span.start >= last.prefix.utf16.count,
                last.prefix.isEmpty || string(in: field, location: span.start - last.prefix.utf16.count, length: last.prefix.utf16.count) == last.prefix,
                last.suffix.isEmpty || string(in: field, location: span.start + length, length: last.suffix.utf16.count) == last.suffix,
                let value = string(in: field, location: span.start, length: length)
            else { return nil }
            text = value
        }
        return (last.text.trimmingCharacters(in: .whitespacesAndNewlines), text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func selectedRange(_ value: AXValue) -> CFRange? {
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return range
    }

    /// Текст, як він вставиться: перша літера за контекстом і пробіли навколо
    static func prepared(_ text: String, around: Surroundings?) -> String {
        guard !text.isEmpty else { return "" }
        return spaced(recased(text, around: around), around: around)
    }

    /// З якої літери починати за текстом перед курсором. Після «.», «?», «!», «…» — з великої; після коми,
    /// двокрапки, слова чи пробілу всередині речення — з малої; на початку поля й рядка, після відкритої
    /// дужки чи лапки нічого не міняємо: тоді лишається те, що написала модель.
    static func casing(after window: String) -> Casing {
        let closers: Set<Character> = [")", "]", "}", "»", "\"", "”", "’"]
        let openers: Set<Character> = ["(", "[", "{", "«", "„", "“"]
        for character in window.reversed() {
            if character.isNewline { return .keep }
            if character == " " || character == "\t" || character == "\u{00A0}" || closers.contains(character) { continue }
            if openers.contains(character) { return .keep }
            return ".!?…".contains(character) ? .upper : .lower
        }
        return .keep
    }

    /// Змінює регістр першої літери: велика — завжди; мала — лише в «звичайному» слові з великою першою
    /// літерою (PhpStorm, UAV, iPhone не чіпаємо)
    static func recased(_ text: String, around: Surroundings?) -> String {
        guard let around, let index = text.firstIndex(where: \.isLetter) else { return text }
        let word = text[index...].prefix { !$0.isWhitespace }
        switch casing(after: around.window) {
        case .keep:
            return text
        case .upper:
            return text.replacingCharacters(in: index...index, with: text[index].uppercased())
        case .lower:
            let rest = word.dropFirst()
            guard text[index].isUppercase, !rest.contains(where: \.isUppercase) else { return text }
            return text.replacingCharacters(in: index...index, with: text[index].lowercased())
        }
    }

    /// Пробіли навколо тексту за сусідніми символами: перед текстом — якщо курсор стоїть одразу після
    /// слова чи розділового знака, після — якщо далі впритул іде слово. Якщо поле не розповідає,
    /// що навколо курсора, — як раніше: пробіл після тексту.
    static func spaced(_ text: String, around: Surroundings?) -> String {
        guard let around else { return text + " " }
        let leading = around.before.map { !$0.isWhitespace && !openers.contains($0) } ?? false
        let trailing = around.after.map { $0.isLetter || $0.isNumber || openers.contains($0) } ?? false
        return (leading ? " " : "") + text + (trailing ? " " : "")
    }

    private static func focusedField(timeout: Float) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        guard let field: AXUIElement = attribute(system, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(field, timeout)
        return field
    }

    /// Координати macOS від верхнього лівого кута основного екрана. Текст не читаємо.
    static func insertionBounds() -> CGRect? {
        guard let field = focusedField(timeout: 0.06) else { return nil }
        if let selection: AXValue = attribute(field, kAXSelectedTextRangeAttribute) {
            var range = CFRange()
            if AXValueGetValue(selection, .cfRange, &range), range.location >= 0 {
                range.length = 0
                var value: CFTypeRef?
                var rect = CGRect.zero
                if let parameter = AXValueCreate(.cfRange, &range),
                    AXUIElementCopyParameterizedAttributeValue(
                        field, kAXBoundsForRangeParameterizedAttribute as CFString,
                        parameter, &value) == .success,
                    let value, CFGetTypeID(value) == AXValueGetTypeID(),
                    AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.height > 0
                {
                    return rect
                }
            }
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position: AXValue = attribute(field, kAXPositionAttribute),
            let dimensions: AXValue = attribute(field, kAXSizeAttribute),
            AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(dimensions, .cgSize, &size),
            size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func surroundings(_ field: AXUIElement) -> Surroundings? {
        guard let rangeValue: AXValue = attribute(field, kAXSelectedTextRangeAttribute),
              let count: Int = attribute(field, kAXNumberOfCharactersAttribute)
        else { return nil }
        guard let selection = selectedRange(rangeValue),
            let span = InsertionSpan(count: count, location: selection.location, length: selection.length)
        else { return nil }
        let start = span.start
        let end = count - span.suffixLength
        var before: Character?
        var after: Character?
        var window = ""
        if start > 0 {
            guard let character = character(in: field, at: start - 1) else { return nil }
            before = character
            let length = min(12, start)
            window = string(in: field, location: start - length, length: length) ?? String(character)
        }
        if end < count {
            guard let character = character(in: field, at: end) else { return nil }
            after = character
        }
        let suffix = end < count ? string(in: field, location: end, length: min(12, count - end)) : ""
        return Surroundings(before: before, after: after, window: window, span: suffix == nil ? nil : span, suffix: suffix ?? "")
    }

    private static func character(in field: AXUIElement, at index: Int) -> Character? {
        string(in: field, location: index, length: 1)?.last
    }

    private static func string(in field: AXUIElement, location: Int, length: Int) -> String? {
        var range = CFRange(location: location, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &value) == .success
        else { return nil }
        return value as? String
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        // AXUIElement і AXValue — CF-типи: `as?` для них не перевіряє тип, тож звіряємо CFTypeID
        if T.self == AXUIElement.self { return CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! T) : nil }
        if T.self == AXValue.self { return CFGetTypeID(value) == AXValueGetTypeID() ? (value as! T) : nil }
        return value as? T
    }

    private static func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }

        // Лише для цього Mac: без цього Universal Clipboard передав би текст на iPhone чи інший Mac поруч
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: transientType)
        let ourChange = pasteboard.changeCount

        pressCommandV()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // Якщо користувач за цей час щось скопіював сам — не чіпаємо
            guard pasteboard.changeCount == ourChange else { return }
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
        }
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9 // фізична клавіша V; ⌘-комбінації працюють і в українській розкладці
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
