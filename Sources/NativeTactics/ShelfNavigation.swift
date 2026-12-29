import Foundation
import AppKit
import GameController

enum ShelfNavDirection: Equatable {
    case left, right, up, down
}

// Use the shared map only. A per-game choice must never affect another shelf item.
// The shelf uses GameController labels, with the bottom face button (Cross on PS) as A.
enum ShelfPadRoutes {
    private static let names: Set<String> = [
        "A", "B", "X", "Y", "LS", "RS", "L", "R", "ZL", "ZR", "PLUS", "MINUS", "LEFT", "UP", "RIGHT", "DOWN"
    ]

    static func parse(_ spec: String) -> [String: String] {
        guard spec.utf8.count < 1024, !spec.utf8.contains(0) else { return [:] }
        var result: [String: String] = [:]
        let trimmed = spec.last == "," ? spec.dropLast() : spec[...]
        for pair in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2, pair.utf8.allSatisfy({ $0 < 128 }) else { return [:] }
            let from = parts[0].uppercased(), to = parts[1].uppercased()
            guard names.contains(from) || from == "GL" || from == "GR",
                  names.contains(to) || to == "NONE" else { return [:] }
            result[from] = to
        }
        return result
    }

    static func shared() -> [String: String] {
        guard ProcessInfo.processInfo.environment["DM_SAVED_CHOICES"] != "0",
              let spec = UserDefaults(suiteName: "org.nativetactics.controlmaps.v1")?
                  .string(forKey: "launcher.DM_PAD_MAP") else { return [:] }
        return parse(spec)
    }
}

enum ShelfGridNav {
    /// Matches `GridItem(.adaptive(minimum: 176, maximum: 204), spacing: 18)` in `LibraryView`.
    static func columnsCount(forWidth width: CGFloat, minCardWidth: CGFloat = 176, spacing: CGFloat = 18) -> Int {
        guard width > 0, minCardWidth > 0 else { return 1 }
        let count = floor((width + spacing) / (minCardWidth + spacing))
        return max(1, Int(exactly: count) ?? 1)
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

// One stick per connection. A neutral event from another controller must not
// release this stick, and reconnecting must not inherit a previous session.
struct ShelfStickSession {
    let id = UUID()
    private var last: (direction: ShelfNavDirection, time: TimeInterval)?

    mutating func take(_ direction: ShelfNavDirection?, at now: TimeInterval) -> ShelfNavDirection? {
        guard let direction else {
            last = nil
            return nil
        }
        if let last, last.direction == direction, now - last.time < 0.22 { return nil }
        last = (direction, now)
        return direction
    }
}

/// Bridges macOS keyboard arrows/Return and physical GameController (DualSense/Xbox/Switch Pro/Joy-Con)
/// to the game shelf while the main Native Tactics window is key and has no sheet open.
final class ShelfInputController {
    var onMove: ((ShelfNavDirection) -> Void)?
    var onActivate: (() -> Void)?

    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var isStarted = false
    private var sessions = [ObjectIdentifier: ShelfStickSession]()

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
                if !event.isARepeat { self.onActivate?() }
                return nil
            default:
                return event
            }
        }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.detach(c) }
        })
        for c in GCController.controllers() {
            attach(c)
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        sessions.removeAll()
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

    private func buttons(_ controller: GCController) -> [(String, GCControllerButtonInput)] {
        var result: [(String, GCControllerButtonInput)] = []
        if let pad = controller.extendedGamepad {
            result = [("A", pad.buttonA), ("B", pad.buttonB), ("X", pad.buttonX), ("Y", pad.buttonY),
                      ("UP", pad.dpad.up), ("DOWN", pad.dpad.down), ("LEFT", pad.dpad.left), ("RIGHT", pad.dpad.right),
                      ("L", pad.leftShoulder), ("R", pad.rightShoulder), ("ZL", pad.leftTrigger), ("ZR", pad.rightTrigger),
                      ("PLUS", pad.buttonMenu)]
            if let input = pad.buttonOptions { result.append(("MINUS", input)) }
            if let input = pad.leftThumbstickButton { result.append(("LS", input)) }
            if let input = pad.rightThumbstickButton { result.append(("RS", input)) }
            // Never guess a rear button from an unrelated paddle, or bind an alias twice.
            let profile = controller.physicalInputProfile.buttons
            for name in ["GL", "GR"] {
                guard let input = profile[name], !result.contains(where: { $0.1 === input }) else { continue }
                result.append((name, input))
            }
        } else if let pad = controller.microGamepad {
            result = [("A", pad.buttonA), ("X", pad.buttonX), ("UP", pad.dpad.up), ("DOWN", pad.dpad.down),
                      ("LEFT", pad.dpad.left), ("RIGHT", pad.dpad.right)]
        }
        return result
    }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        let state = ShelfStickSession()
        sessions[id] = state
        let session = state.id
        for (name, button) in buttons(controller) {
            button.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                DispatchQueue.main.async {
                    guard let self, self.sessions[id]?.id == session else { return }
                    switch ShelfPadRoutes.shared()[name] ?? name {
                    case "A": self.handleControllerActivate()
                    case "UP": self.handleControllerMove(.up)
                    case "DOWN": self.handleControllerMove(.down)
                    case "LEFT": self.handleControllerMove(.left)
                    case "RIGHT": self.handleControllerMove(.right)
                    default: break
                    }
                }
            }
        }
        controller.extendedGamepad?.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            DispatchQueue.main.async {
                guard let self, self.sessions[id]?.id == session else { return }
                self.handleStick(x: x, y: y, controller: id)
            }
        }
    }

    private func detach(_ controller: GCController) {
        sessions.removeValue(forKey: ObjectIdentifier(controller))
        for (_, button) in buttons(controller) { button.pressedChangedHandler = nil }
        controller.extendedGamepad?.leftThumbstick.valueChangedHandler = nil
    }

    private func handleControllerMove(_ dir: ShelfNavDirection) {
        guard canHandleInput() else { return }
        onMove?(dir)
    }

    private func handleControllerActivate() {
        guard canHandleInput() else { return }
        onActivate?()
    }

    private func handleStick(x: Float, y: Float, controller: ObjectIdentifier) {
        let threshold: Float = 0.55
        let dir: ShelfNavDirection?
        if abs(x) >= abs(y), abs(x) >= threshold {
            dir = x > 0 ? .right : .left
        } else if abs(y) >= threshold {
            dir = y > 0 ? .up : .down
        } else {
            dir = nil
        }
        guard let dir = sessions[controller]?.take(dir, at: ProcessInfo.processInfo.systemUptime) else { return }
        handleControllerMove(dir)
    }
}
