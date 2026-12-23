import AppKit
import SwiftUI

final class HistoryPanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var finish: ((String?, Bool) -> Void)?

    func show(_ items: [String], completion: @escaping (String?, Bool) -> Void) {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Історія диктувань"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(
            rootView: HistoryList(items: items) { [weak self] text, insert in
                self?.close(text, insert: insert)
            })
        panel = window
        finish = completion
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { close(nil) }

    func close(_ text: String?, insert: Bool = false) {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        let completion = finish
        finish = nil
        completion?(text, insert)
    }
}

private struct HistoryList: View {
    let items: [String]
    let choose: (String?, Bool) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let matches = DictationHistory.matches(items, query: query)
        VStack(spacing: 12) {
            TextField("Знайти серед останніх 30 диктувань", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if let first = matches.first { choose(first, true) } }
            if matches.isEmpty {
                ContentUnavailableView(items.isEmpty ? "Історія порожня" : "Збігів немає", systemImage: "clock")
            } else {
                List(matches.indices, id: \.self) { index in
                    let text = matches[index]
                    HStack {
                        Text(text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).help(text)
                        Button {
                            choose(text, false)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("Скопіювати")
                        Button("Вставити") { choose(text, true) }
                    }
                    .padding(.vertical, 5)
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Text("↵ — вставити перший збіг").foregroundStyle(.secondary)
                Spacer()
                Button("Закрити") { choose(nil, false) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 390)
        .onAppear { focused = true }
    }
}
