import Foundation
import AppKit
import GameController

enum ShelfNavDirection: Equatable {
    case left, right, up, down
}

enum ShelfGridNav {
    /// Matches `GridItem(.adaptive(minimum: 176, maximum: 204), spacing: 18)` in `LibraryView`.
    static func columnsCount(forWidth width: CGFloat, minCardWidth: CGFloat = 176, spacing: CGFloat = 18) -> Int {
        guard width > 0, minCardWidth > 0 else { return 1 }
        return max(1, Int(floor((width + spacing) / (minCardWidth + spacing))))
    }

    static func nextSelection(current: String?, ids: [String], direction: ShelfNavDirection, columns: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        let cols = max(1, columns)
        guard let current, let idx = ids.firstIndex(of: current) else {
            return ids[0]
        }
        switch direction {
        case .left:
            return ids[max(0, idx - 1)]
        case .right:
            return ids[min(ids.count - 1, idx + 1)]
        case .up:
            return idx >= cols ? ids[idx - cols] : ids[idx]
        case .down:
            let curRow = idx / cols
            let lastRow = (ids.count - 1) / cols
            guard curRow < lastRow else { return ids[idx] }
            return ids[min(ids.count - 1, idx + cols)]
        }
    }
}

/// Bridges macOS keyboard arrows/Return and physical GameController (DualSense/Xbox/Switch Pro/Joy-Con)
/// to the game shelf while the main Native Tactics window is key and has no sheet open.
final class ShelfInputController {
    var onMove: ((ShelfNavDirection) -> Void)?
    var onActivate: (() -> Void)?

    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var lastStickMove: TimeInterval = 0
    private var lastStickDir: ShelfNavDirection? = nil
    private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.canHandleInput(for: event.window) else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            guard mods.isEmpty else { return event }
            switch event.keyCode {
            case 123: // Left Arrow
                self.onMove?(.left); return nil
            case 124: // Right Arrow
                self.onMove?(.right); return nil
            case 125: // Down Arrow
                self.onMove?(.down); return nil
            case 126: // Up Arrow
                self.onMove?(.up); return nil
            case 36, 76, 49: // Return, Keypad Enter, Space
                self.onActivate?(); return nil
            default:
                return event
            }
        }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        })
        for c in GCController.controllers() {
            attach(c)
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        for c in GCController.controllers() {
            detach(c)
        }
    }

    deinit { stop() }

    private func canHandleInput(for window: NSWindow? = nil) -> Bool {
        guard NSApp.isActive, let win = NSApp.keyWindow, win.title == "Native Tactics",
              window == nil || window === win, win.attachedSheet == nil else { return false }
        if win.firstResponder is NSTextView || win.firstResponder is NSTextField {
            return false
        }
        return true
    }

    private func attach(_ controller: GCController) {
        if let pad = controller.extendedGamepad {
            pad.dpad.up.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.up) }
            }
            pad.dpad.down.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.down) }
            }
            pad.dpad.left.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.left) }
            }
            pad.dpad.right.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.right) }
            }
            pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
                DispatchQueue.main.async { self?.handleStick(x: x, y: y) }
            }
            pad.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerActivate() }
            }
        } else if let micro = controller.microGamepad {
            micro.dpad.up.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.up) }
            }
            micro.dpad.down.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.down) }
            }
            micro.dpad.left.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.left) }
            }
            micro.dpad.right.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerMove(.right) }
            }
            micro.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async { self?.handleControllerActivate() }
            }
        }
    }

    private func detach(_ controller: GCController) {
        if let pad = controller.extendedGamepad {
            pad.dpad.up.pressedChangedHandler = nil
            pad.dpad.down.pressedChangedHandler = nil
            pad.dpad.left.pressedChangedHandler = nil
            pad.dpad.right.pressedChangedHandler = nil
            pad.leftThumbstick.valueChangedHandler = nil
            pad.buttonA.pressedChangedHandler = nil
        }
        if let micro = controller.microGamepad {
            micro.dpad.up.pressedChangedHandler = nil
            micro.dpad.down.pressedChangedHandler = nil
            micro.dpad.left.pressedChangedHandler = nil
            micro.dpad.right.pressedChangedHandler = nil
            micro.buttonA.pressedChangedHandler = nil
        }
    }

    private func handleControllerMove(_ dir: ShelfNavDirection) {
        guard canHandleInput() else { return }
        onMove?(dir)
    }

    private func handleControllerActivate() {
        guard canHandleInput() else { return }
        onActivate?()
    }

    private func handleStick(x: Float, y: Float) {
        let threshold: Float = 0.55
        let dir: ShelfNavDirection?
        if abs(x) >= abs(y), abs(x) >= threshold {
            dir = x > 0 ? .right : .left
        } else if abs(y) >= threshold {
            dir = y > 0 ? .up : .down
        } else {
            dir = nil
        }
        guard let dir else {
            lastStickDir = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if dir == lastStickDir && (now - lastStickMove) < 0.22 {
            return
        }
        lastStickDir = dir
        lastStickMove = now
        handleControllerMove(dir)
    }
}
