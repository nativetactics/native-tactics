import SwiftUI
import AppKit
import AVFoundation

enum LaunchIntroPrefs {
    static let showKey = "ntShowLaunchIntro"

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: showKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: showKey)
    }

    static func videoURL() -> URL? {
        Bundle.main.url(forResource: "nt-intro-glow", withExtension: "mp4")
    }
}

final class LaunchIntroController: ObservableObject {
    static let shared = LaunchIntroController()
    @Published var isVisible: Bool
    @Published var opacity: Double = 1.0
    private var finished = false

    private init() {
        let shouldShow = LaunchIntroPrefs.isEnabled && LaunchIntroPrefs.videoURL() != nil
        self.isVisible = shouldShow
        self.finished = !shouldShow
    }

    func dismiss(duration: Double = 0.4) {
        guard !finished else { return }
        finished = true
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: duration)) {
                self.opacity = 0.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) {
                self.isVisible = false
            }
        }
    }
}

private final class IntroPlayerHostView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var fallbackWork: DispatchWorkItem?
    var onDismiss: ((Double) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func start(url: URL) {
        guard player == nil else { return }
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.actionAtItemEnd = .pause
        player = p
        playerLayer.player = p

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.finish(duration: 0.4)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            // Skip on Esc (53), Space (49), Return (36), Keypad Enter (76)
            if event.keyCode == 53 || event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
                self.finish(duration: 0.25)
                return nil
            }
            return event
        }

        let work = DispatchWorkItem { [weak self] in
            self?.finish(duration: 0.4)
        }
        fallbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5, execute: work)

        p.play()
    }

    override func mouseDown(with event: NSEvent) {
        finish(duration: 0.25)
    }

    private func finish(duration: Double) {
        cleanup()
        onDismiss?(duration)
    }

    func cleanup() {
        fallbackWork?.cancel()
        fallbackWork = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        if let mon = keyMonitor {
            NSEvent.removeMonitor(mon)
            keyMonitor = nil
        }
        player?.pause()
        player = nil
        playerLayer.player = nil
    }

    deinit {
        cleanup()
    }
}

private struct IntroVideoPlayerRepresentable: NSViewRepresentable {
    let url: URL
    let onDismiss: (Double) -> Void

    func makeNSView(context: Context) -> IntroPlayerHostView {
        let v = IntroPlayerHostView()
        v.onDismiss = onDismiss
        v.start(url: url)
        return v
    }

    func updateNSView(_ nsView: IntroPlayerHostView, context: Context) {}

    static func dismantleNSView(_ nsView: IntroPlayerHostView, coordinator: ()) {
        nsView.cleanup()
    }
}

struct LaunchIntroOverlay: View {
    @ObservedObject private var controller = LaunchIntroController.shared

    var body: some View {
        if controller.isVisible, let url = LaunchIntroPrefs.videoURL() {
            ZStack {
                Color.black
                IntroVideoPlayerRepresentable(url: url) { duration in
                    controller.dismiss(duration: duration)
                }
            }
            .opacity(controller.opacity)
            .ignoresSafeArea()
            .allowsHitTesting(controller.opacity > 0.05)
        }
    }
}
