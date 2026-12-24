import AppKit

/// Вікно «поправити текст перед вставкою»: Enter — вставити, ⌥Enter — новий рядок, Esc — скасувати.
/// Під текстом видно, які заміни спрацюють, і список змін, які можна додати в заміни.
final class EditPanel: NSObject, NSTextViewDelegate, NSWindowDelegate {
    private var panel: NSPanel?
    private var textView: NSTextView?
    private var preview: NSTextField?
    private var replacements: (() -> Replacements)?
    private var original = ""
    private var memory = CorrectionMemory()

    func clearMemory() { memory = CorrectionMemory() }
    /// Найдрібніші зміни слів із позицій у тексті; сусідні користувач може з'єднати в одну заміну
    private var atoms: [Atom] = []
    /// Рядки списку: одна заміна або кілька з'єднаних сусідніх
    private var rows: [Row] = []
    /// Межі між сусідніми змінами, які користувач з'єднав (ключ — `boundaryKey`)
    private var joined = Set<String>()
    /// Позначені користувачем пропозиції замін (ключ — пара)
    private var accepted = Set<String>()
    private var stack: NSStackView?
    private var selectAllButton: NSButton?
    private var completion: ((Result?) -> Void)?

    struct Atom {
        var aStart: Int, aEnd: Int, bStart: Int, bEnd: Int
        var from: String, to: String
    }

    struct Row {
        var atomRange: ClosedRange<Int>
        var from: String, to: String
        /// Далі є сусідня зміна впритул, яку можна з'єднати
        var canJoinNext: Bool
    }

    /// Виправлений текст і заміни, які користувач позначив
    struct Result {
        let text: String
        let rules: [(from: String, to: String)]
    }

    /// `completion` отримує результат або nil, якщо вікно скасовано
    func show(_ text: String, corrected: String? = nil, replacements: @escaping () -> Replacements, completion: @escaping (Result?) -> Void) {
        finish(nil)
        self.replacements = replacements
        self.completion = completion
        original = text
        atoms = []
        rows = []
        joined = []
        accepted = []

        var style: NSWindow.StyleMask = [.titled, .closable]
        if corrected == nil { style.insert(.nonactivatingPanel) }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 356),
                            styleMask: style, backing: .buffered, defer: false)
        if corrected == nil {
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        panel.title = corrected == nil ? "Поправте текст перед вставкою" : "Які заміни запам’ятати?"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 204, width: 528, height: 136))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 15)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.string = corrected ?? text
        textView.isEditable = corrected == nil
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        scroll.documentView = textView

        let preview = NSTextField(wrappingLabelWithString: "")
        preview.font = .systemFont(ofSize: 12)
        preview.textColor = .secondaryLabelColor
        preview.frame = NSRect(x: 16, y: 142, width: 528, height: 56)

        // Список змін, які можна додати в заміни: прокручується, коли їх багато
        let listScroll = NSScrollView(frame: NSRect(x: 16, y: 52, width: 528, height: 66))
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        document.addSubview(stack)
        listScroll.documentView = document
        let clip = listScroll.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])

        let selectAll = NSButton(title: "Вибрати все", target: self, action: #selector(selectAllTapped))
        selectAll.bezelStyle = .inline
        selectAll.controlSize = .small
        selectAll.frame = NSRect(x: 444, y: 120, width: 100, height: 18)
        selectAll.isHidden = true

        let hint = NSTextField(labelWithString: "↵ — вставити · ⌥↵ — новий рядок · esc — скасувати")
        if corrected != nil { hint.stringValue = "Текст у програмі не зміниться" }
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 16, y: 22, width: 310, height: 16)

        let insert = NSButton(title: "Вставити", target: self, action: #selector(insertPressed))
        if corrected != nil { insert.title = "Зберегти" }
        insert.frame = NSRect(x: 444, y: 16, width: 100, height: 28)
        insert.bezelStyle = .rounded
        insert.keyEquivalent = "\r"
        let cancel = NSButton(title: "Скасувати", target: self, action: #selector(cancelPressed))
        cancel.frame = NSRect(x: 336, y: 16, width: 100, height: 28)
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"

        for view in [scroll, preview, listScroll, selectAll, hint, insert, cancel] { panel.contentView?.addSubview(view) }

        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: (area.midX - 280).rounded(), y: (area.midY - 178).rounded()))
        }
        self.panel = panel
        self.textView = textView
        self.preview = preview
        self.stack = stack
        self.selectAllButton = selectAll
        if let corrected {
            atoms = Self.wordChanges(from: text, to: corrected)
            preview.stringValue =
                atoms.isEmpty
                ? "Змін у словах не знайдено. Заміни не додаватимуться."
                : "Позначте потрібні заміни. Решту Holos не додасть. Зірочка ★ позначає повторну правку."
            rebuildList()
        } else {
            updatePreview(text)
        }
        if corrected != nil { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
    }

    /// Повторне ⌃⌥H повертає фокус без перебудови списку замін і зміни адресата вставки.
    func focusEditor() -> Bool {
        guard let panel, let textView, textView.isEditable else { return false }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        return true
    }

    @objc private func insertPressed() { finish(textView?.string) }
    @objc private func cancelPressed() { finish(nil) }

    func windowWillClose(_ notification: Notification) { finish(nil) }

    func textDidChange(_ notification: Notification) {
        guard let text = textView?.string else { return }
        updatePreview(text)
        atoms = Self.wordChanges(from: original, to: text)
        rebuildList()
    }

    /// Enter вставляє, ⌥Enter лишає новий рядок
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        finish(textView.string)
        return true
    }

    // MARK: - Заміни, що спрацюють

    private func updatePreview(_ text: String) {
        guard let preview, let rules = replacements?() else { return }
        let hits = rules.applied(to: text)
        if hits.isEmpty {
            preview.stringValue = "Замін немає — вставиться як є."
        } else {
            let list = hits.map { "«\($0.from)» → " + ($0.to.isEmpty ? "(прибрати)" : "«\($0.to)»") }.joined(separator: ", ")
            preview.stringValue = "Заміни: \(list)\nВставиться: \(rules.apply(to: text))"
        }
    }

    // MARK: - Список нових замін

    /// Рядки з атомів: сусідні зміни, межу між якими з'єднано, — одна заміна
    private func rebuildList() {
        guard let stack else { return }
        rows = []
        for (index, atom) in atoms.enumerated() {
            if let last = rows.last, joined.contains(Self.boundaryKey(atoms[index - 1], atom)),
               Self.adjacent(atoms[index - 1], atom) {
                rows[rows.count - 1].atomRange = last.atomRange.lowerBound...index
                rows[rows.count - 1].from += " " + atom.from
                rows[rows.count - 1].to += (atom.to.isEmpty || last.to.isEmpty ? "" : " ") + atom.to
            } else {
                rows.append(Row(atomRange: index...index, from: atom.from, to: atom.to, canJoinNext: false))
            }
        }
        for index in rows.indices {
            let last = rows[index].atomRange.upperBound
            rows[index].canJoinNext = last + 1 < atoms.count && Self.adjacent(atoms[last], atoms[last + 1])
        }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        selectAllButton?.isHidden = rows.isEmpty
        selectAllButton?.title = rows.allSatisfy({ accepted.contains(Self.key($0)) }) ? "Зняти все" : "Вибрати все"
        for (index, row) in rows.enumerated() {
            let target = row.to.isEmpty ? "(прибрати)" : "«\(row.to)»"
            let box = NSButton(checkboxWithTitle: "«\(row.from)» → \(target)", target: self, action: #selector(rowToggled(_:)))
            if memory.repeated(row.from, row.to) {
                box.title = "★ " + box.title
                box.toolTip = "Ви вже виправляли цю фразу раніше"
            }
            box.tag = index
            box.state = accepted.contains(Self.key(row)) ? .on : .off
            box.lineBreakMode = .byTruncatingTail
            box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let line = NSStackView(views: [box])
            line.spacing = 8
            if row.atomRange.count > 1 {
                line.addArrangedSubview(Self.smallButton("Роз'єднати", tag: index, target: self, action: #selector(splitTapped(_:))))
            }
            if row.canJoinNext {
                line.addArrangedSubview(Self.smallButton("З'єднати з наступною", tag: index, target: self, action: #selector(joinTapped(_:))))
            }
            stack.addArrangedSubview(line)
        }
    }

    private static func smallButton(_ title: String, tag: Int, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .inline
        button.controlSize = .small
        button.tag = tag
        return button
    }

    @objc private func rowToggled(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let key = Self.key(rows[sender.tag])
        if sender.state == .on { accepted.insert(key) } else { accepted.remove(key) }
        rebuildList()
    }

    /// Позначити всі пропозиції, а коли вже всі позначені — зняти
    @objc private func selectAllTapped() {
        let keys = rows.map(Self.key)
        if keys.allSatisfy(accepted.contains) { keys.forEach { accepted.remove($0) } } else { accepted.formUnion(keys) }
        rebuildList()
    }

    @objc private func joinTapped(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let last = rows[sender.tag].atomRange.upperBound
        guard last + 1 < atoms.count else { return }
        joined.insert(Self.boundaryKey(atoms[last], atoms[last + 1]))
        rebuildList()
    }

    @objc private func splitTapped(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let range = rows[sender.tag].atomRange
        for index in range.lowerBound..<range.upperBound {
            joined.remove(Self.boundaryKey(atoms[index], atoms[index + 1]))
        }
        rebuildList()
    }

    private static func key(_ row: Row) -> String { row.from + "\u{1}" + row.to }

    private static func boundaryKey(_ left: Atom, _ right: Atom) -> String {
        left.from + "\u{1}" + left.to + "\u{2}" + right.from + "\u{1}" + right.to
    }

    /// Зміни стоять упритул: між ними немає незмінених слів
    private static func adjacent(_ left: Atom, _ right: Atom) -> Bool {
        left.aEnd == right.aStart && left.bEnd == right.bStart
    }

    /// Усі місця, де слова змінено: порівняння по словах (найдовша спільна підпослідовність). Ділянка, де
    /// стільки ж слів прибрано й додано, розбивається на пари слово → слово; решта лишається однією зміною.
    /// Вставки без заміненого слова пропускаємо, ділянки довші за 4 слова теж.
    static func wordChanges(from old: String, to new: String) -> [Atom] {
        let trim = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        func words(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: trim) }.filter { !$0.isEmpty }
        }
        let a = words(old), b = words(new)
        let n = a.count, m = b.count
        guard n <= 1200, m <= 1200 else { return [] }
        let left = a.map { $0.lowercased() }
        let right = b.map { $0.lowercased() }
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = left[i] == right[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var result: [Atom] = []
        var runA = 0, runB = 0
        func flush(_ i: Int, _ j: Int) {
            let removed = Array(a[runA..<i]), added = Array(b[runB..<j])
            if !removed.isEmpty, removed.count <= 4, added.count <= 4 {
                if removed.count == added.count, removed.count > 1 {
                    for k in 0..<removed.count {
                        result.append(Atom(aStart: runA + k, aEnd: runA + k + 1, bStart: runB + k, bEnd: runB + k + 1,
                                           from: removed[k].lowercased(), to: added[k]))
                    }
                } else {
                    result.append(Atom(aStart: runA, aEnd: i, bStart: runB, bEnd: j,
                                       from: removed.joined(separator: " ").lowercased(), to: added.joined(separator: " ")))
                }
            }
            runA = i
            runB = j
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, left[i] == right[j] {
                flush(i, j)
                if a[i] != b[j] {
                    result.append(Atom(aStart: i, aEnd: i + 1, bStart: j, bEnd: j + 1, from: left[i], to: b[j]))
                }
                i += 1; j += 1
                runA = i; runB = j
            } else if j >= m || (i < n && lcs[i + 1][j] >= lcs[i][j + 1]) {
                i += 1
            } else {
                j += 1
            }
        }
        flush(i, j)
        return Array(result.prefix(30))
    }

    // MARK: - Завершення

    private func finish(_ text: String?) {
        guard let completion else { return }
        let rules = rows.filter { accepted.contains(Self.key($0)) }.map { (from: $0.from, to: $0.to) }
        if text != nil { memory.remember(atoms) }
        self.completion = nil
        original = ""
        atoms = []
        rows = []
        joined = []
        accepted = []
        let panel = self.panel
        self.panel = nil
        textView = nil
        stack = nil
        selectAllButton = nil
        preview = nil
        replacements = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        completion(text.map { Result(text: $0, rules: rules) })
    }
}

/// Документ прокручуваного списку: відлік зверху, щоб список починався з першого рядка
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
