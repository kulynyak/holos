import AppKit
import SwiftUI

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    enum Tab: Int, CaseIterable {
        case general, microphone, recognition, replacements, workflow
    }

    private let tabs = SettingsTabViewController()
    private let defaults: UserDefaults
    private static let frameKey = "settingsWindowFrame"
    private static let manualKey = "settingsWindowPreferredHeight"
    private var presented = false
    private var automatic = true
    private var preferredHeight: CGFloat = 0
    private var resizeStartHeight: CGFloat?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .resizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 430, height: 280)
        window.setContentSize(NSSize(width: 580, height: 650))
        super.init(window: window)
        window.delegate = self
        tabs.onHeight = { [weak self] height in self?.fit(height) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(_ tab: Tab) {
        tabs.selectedTabViewItemIndex = tab.rawValue
    }

    static func bounded(_ frame: NSRect, in area: NSRect) -> NSRect {
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        return NSRect(
            x: min(max(frame.minX, area.minX), area.maxX - width),
            y: min(max(frame.maxY - height, area.minY), area.maxY - height),
            width: width, height: height)
    }

    func show(_ tab: Tab? = nil) {
        guard let window else { return }
        if let tab { select(tab) }
        if !window.isVisible { restoreFrame() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func restoreFrame() {
        guard let window else { return }
        let saved = defaults.string(forKey: Self.frameKey).map(NSRectFromString) ?? .zero
        let screens = NSScreen.screens
        let previous = screens.filter { $0.visibleFrame.intersects(saved) }.max {
            $0.visibleFrame.intersection(saved).area < $1.visibleFrame.intersection(saved).area
        }
        automatic = true
        preferredHeight = CGFloat(defaults.double(forKey: Self.manualKey))
        if let screen = previous ?? screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            var frame = saved.isEmpty ? window.frame : saved
            if previous == nil {
                frame.origin = NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded())
            }
            window.setFrame(Self.bounded(frame, in: area), display: false)
        }
        presented = true
        tabs.fitSelected()
    }

    private func fit(_ height: CGFloat) {
        guard automatic, let window, !window.inLiveResize, height > 0 else { return }
        let old = window.frame
        var frame = old
        frame.size.height = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: old.width, height: ceil(height))).height
        frame.size.height = max(frame.height, preferredHeight)
        frame.origin.y = old.maxY - frame.height
        // У режимі створення знімків тестове вікно навмисне розташоване поза екраном.
        if presented, let area = window.screen?.visibleFrame { frame = Self.bounded(frame, in: area) }
        if frame != old { window.setFrame(frame, display: true) }
    }

    private func saveFrame() {
        guard presented, let window else { return }
        defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowWillClose(_ notification: Notification) { saveFrame() }

    func windowWillStartLiveResize(_ notification: Notification) {
        resizeStartHeight = window?.frame.height
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let height = window?.frame.height, let start = resizeStartHeight, height != start {
            automatic = false
            preferredHeight = height
            if presented { defaults.set(Double(height), forKey: Self.manualKey) }
        } else if automatic {
            tabs.fitSelected()
        }
        resizeStartHeight = nil
        saveFrame()
    }
}

extension NSRect {
    fileprivate var area: CGFloat { width * height }
}

private final class SettingsTabViewController: NSTabViewController {
    var onHeight: ((CGFloat) -> Void)?
    private var heights = [Int: CGFloat]()

    init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        addPane("Загальні", symbol: "gearshape", GeneralPane())
        addPane("Мікрофон", symbol: "mic", MicrophonePane())
        addPane("Розпізнавання", symbol: "waveform", RecognitionPane())
        addPane("Заміни", symbol: "arrow.triangle.swap", ReplacementsPane())
        addPane("Поведінка", symbol: "slider.horizontal.3", WorkflowPane())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func addPane<Pane: View>(_ title: String, symbol: String, _ pane: Pane) {
        let index = tabViewItems.count
        let controller = NSHostingController(rootView: measured(pane, index: index))
        controller.sizingOptions = []
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        addTabViewItem(item)
    }

    @ViewBuilder
    private func measured<Pane: View>(_ pane: Pane, index: Int) -> some View {
        if #available(macOS 15, *) {
            pane.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            } action: { [weak self] _, height in
                DispatchQueue.main.async {
                    guard let self, height > 0 else { return }
                    self.heights[index] = height
                    if self.selectedTabViewItemIndex == index { self.fitSelected() }
                }
            }
        } else {
            pane
        }
    }

    func fitSelected() {
        // macOS 14 не повідомляє розмір вмісту форми. Залишаємо місце для додаткових рядків.
        let index = selectedTabViewItemIndex
        guard tabViewItems.indices.contains(index) else { return }
        if #available(macOS 15, *) {
            if let height = heights[index] { onHeight?(height) }
        } else {
            onHeight?([850, 440, 1300, 560, 720][index])
        }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitSelected()
    }
}
