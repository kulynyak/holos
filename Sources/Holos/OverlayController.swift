import AppKit
import SwiftUI

/// Плаваюча пігулка біля курсора. Не активується й не перехоплює фокус —
/// інакше ⌘V потрапив би не в те вікно.
final class OverlayController {
    let model = OverlayModel()
    private let panel: NSPanel
    private var pendingHide: DispatchWorkItem?

    var menuPoint: NSPoint? { panel.isVisible ? NSPoint(x: panel.frame.midX, y: panel.frame.minY - 4) : nil }
    private var placement = 0
    private let lookup = DispatchQueue(label: "holos.overlay.position", qos: .userInitiated)

    init(shortcutAvailable: Bool, showHistory: @escaping () -> Void) {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 328, height: 86),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = OverlayHostingView(rootView: OverlayView(model: model, showHistory: showHistory, shortcutAvailable: shortcutAvailable))
    }

    func show(_ phase: OverlayPhase) {
        pendingHide?.cancel()
        let needsPosition = phase == .recording || model.phase == .hidden
        model.set(phase)
        guard needsPosition else { return }
        placement += 1
        let request = placement
        if Settings.shared.overlayPosition != .caret {
            position(nil)
            panel.orderFrontRegardless()
            return
        }
        // Чужа програма може не відповідати. Не затримуємо обробку клавіш.
        lookup.async { [weak self] in
            let bounds = TextInserter.insertionBounds()
            DispatchQueue.main.async {
                guard let self, self.placement == request, self.model.phase != .hidden else { return }
                self.position(bounds)
                self.panel.orderFrontRegardless()
            }
        }
    }

    func hide(after delay: TimeInterval = 0) {
        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.panel.ignoresMouseEvents = true
            self.model.set(.hidden)
            // Даємо анімації зникнення завершитися
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if self.model.phase == .hidden { self.panel.orderOut(nil) }
            }
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    static func origin(near anchor: CGRect, size: CGSize, in area: CGRect) -> CGPoint {
        let below = anchor.minY - size.height - 8
        let above = anchor.maxY + 8
        let y = below >= area.minY || above + size.height > area.maxY ? below : above
        let x = anchor.midX - size.width / 2
        return CGPoint(
            x: max(area.minX, min(x, area.maxX - size.width)),
            y: max(area.minY, min(y, area.maxY - size.height)))
    }

    private func position(_ bounds: CGRect?) {
        panel.ignoresMouseEvents = false
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let mouse = NSEvent.mouseLocation
        var anchor = CGRect(origin: mouse, size: .zero)
        if var rect = bounds, rect.width.isFinite, rect.height.isFinite {
            rect.origin.y = primary.frame.maxY - rect.maxY
            if let screen = screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }),
                rect.height < screen.visibleFrame.height / 2
            {
                anchor = rect
            }
        }
        let center = CGPoint(x: anchor.midX, y: anchor.midY)
        let screen = screens.first { $0.frame.contains(center) } ?? NSScreen.main ?? primary
        if Settings.shared.overlayPosition == .bottom {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - panel.frame.width / 2, y: screen.visibleFrame.minY + 12))
            return
        }
        panel.setFrameOrigin(Self.origin(near: anchor, size: panel.frame.size, in: screen.visibleFrame.insetBy(dx: 4, dy: 4)))
    }
}

private final class OverlayHostingView: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
