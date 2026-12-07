import SwiftUI
import AppKit
import Network
import GameController
import AVFoundation
import CoreVideo
import RemoteWire

/// Thread-safe latest-frame mailbox owned by one Remote join session.
final class RemoteFrameMailbox {
    let sessionID: Int
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var scheduled = false
    private weak var client: RemoteClient?
    private var ended = false

    init(sessionID: Int, client: RemoteClient) {
        self.sessionID = sessionID
        self.client = client
    }

    func markEnded() {
        lock.lock(); ended = true; pending = nil; scheduled = false; lock.unlock()
    }

    /// Called on the client queue. Schedules at most one main drain for the latest frame.
    func offer(_ pixel: CVPixelBuffer, display: @escaping (CVPixelBuffer) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !ended, client != nil else { return }
        pending = pixel
        guard !scheduled else { return }
        scheduled = true
        let sid = sessionID
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.scheduled = false
            let frame = self.pending
            self.pending = nil
            let live = !self.ended && self.sessionID == sid && self.client != nil
            self.lock.unlock()
            if live, let frame { display(frame) }
        }
    }
}

final class RemoteModel: ObservableObject {
    enum ConnectMode: String { case discovered, manual }
    @Published var connectMode: ConnectMode = .discovered
    @Published var hosts: [NWBrowser.Result] = []
    @Published var selected = ""
    @Published var address = ""
    @Published var code = ""
    @Published var inputError: String? = nil
    @Published var showDetails = false
    @Published var status = L.t("Choose a host or enter its LAN address", "Выберите хост или введите адрес в локальной сети")
    @Published var connected = false
    @Published var connecting = false
    @Published var sessionEnded = false
    @Published var stats = ""
    @Published var preview: NSImage?
    @Published var audioMuted = false {
        didSet { audio.setMuted(audioMuted) }
    }
    var browser: NWBrowser?, client: RemoteClient?, poll: Timer?, keys = Set<UInt16>(), held: UInt64 = 0
    /// Monotonic session id so late frames from a previous join are dropped.
    private var sessionID = 0
    private var mailbox: RemoteFrameMailbox?
    private let audio = RemoteAudioPlayer()
    weak var window: NSWindow?
    var video = RemoteVideoSurface()

    static func displayName(for endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .service(let name, _, _, _): return name
        case .hostPort(let host, let port): return "\(host):\(port)"
        default: return endpoint.debugDescription
        }
    }

    struct ResolveError: Error { let message: String }

    static func resolveEndpoint(mode: ConnectMode, address: String, selected: String, hosts: [NWBrowser.Result]) -> Result<NWEndpoint, ResolveError> {
        switch mode {
        case .manual:
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let split = trimmed.lastIndex(of: ":"),
                  let port = UInt16(trimmed[trimmed.index(after: split)...]),
                  port > 0 else {
                return .failure(ResolveError(message: L.t("Enter a valid LAN IP:port (for example 192.168.1.10:42420).", "Введите корректный локальный IP:порт (например 192.168.1.10:42420).")))
            }
            let host = String(trimmed[..<split]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            guard !host.isEmpty, rw_lan(host) == 1 else {
                return .failure(ResolveError(message: L.t("Only local network (LAN) addresses are allowed.", "Разрешены только адреса локальной сети (LAN).")))
            }
            return .success(.hostPort(host: .init(host), port: .init(rawValue: port)!))
        case .discovered:
            guard !selected.isEmpty,
                  let found = hosts.first(where: { $0.endpoint.debugDescription == selected })?.endpoint else {
                return .failure(ResolveError(message: L.t("Choose a discovered Mac from the list.", "Выберите найденный Mac из списка.")))
            }
            return .success(found)
        }
    }

    func browse() {
        guard ProcessInfo.processInfo.environment["STM_REMOTE_NO_BONJOUR"] != "1" else { return }
        let b = NWBrowser(for: .bonjour(type: "_nativetactics._tcp", domain: nil), using: .tcp); browser = b
        b.browseResultsChangedHandler = { [weak self] result, _ in DispatchQueue.main.async {
            guard let self else { return }
            self.hosts = result.sorted { Self.displayName(for: $0.endpoint) < Self.displayName(for: $1.endpoint) }
            if self.selected.isEmpty, let first = self.hosts.first { self.selected = first.endpoint.debugDescription }
        } }
        b.stateUpdateHandler = { [weak self] state in if case .failed = state { DispatchQueue.main.async { self?.status = L.t("Discovery unavailable; switch to Enter address", "Поиск недоступен; переключитесь на «Ввести адрес»") } } }; b.start(queue: .global(qos: .utility))
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
    }
    func join() {
        inputError = nil
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanCode.count == 6 && cleanCode.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            let msg = L.t("Enter the six-digit code shown on the host Mac.", "Введите шестизначный код с экрана хост-Mac.")
            inputError = msg; status = msg; return
        }
        let endpoint: NWEndpoint
        switch Self.resolveEndpoint(mode: connectMode, address: address, selected: selected, hosts: hosts) {
        case .success(let ep): endpoint = ep
        case .failure(let err): inputError = err.message; status = err.message; return
        }
        disconnect(); connecting = true; sessionEnded = false; status = L.t("Pairing…", "Подключение…")
        sessionID &+= 1
        let sid = sessionID
        let c = RemoteClient(); client = c
        let box = RemoteFrameMailbox(sessionID: sid, client: c)
        mailbox = box
        c.onChange = { [weak self, weak c, weak box] in
            guard let c else { return }
            let paired = c.paired, ended = c.ended, summary = c.stats(), error = c.error
            if ended { box?.markEnded() }
            DispatchQueue.main.async {
                guard let self, self.client === c, self.sessionID == sid else { return }
                if paired && !self.connected { self.window?.makeFirstResponder(self.video) }
                self.connected = paired; self.connecting = !paired && !ended
                self.sessionEnded = ended
                self.status = paired ? L.t("Connected · P2 input while this window is active", "Подключено · ввод P2, пока это окно активно") : (error ?? L.t("Disconnected", "Отключено"))
                if !paired, let error { self.inputError = error }
                self.stats = String(format: "RTT %.1f ms · %.1f FPS · %.0f kbps", summary["rtt_ms"] as? Double ?? 0, summary["fps"] as? Double ?? 0, summary["kbps"] as? Double ?? 0)
                if ended { self.stopPoll() }
            }
        }
        c.onFrame = { [weak self, weak c, weak box] pixel in
            guard let box else { return }
            box.offer(pixel) { [weak self, weak c] frame in
                guard let self, let c, self.client === c, self.sessionID == sid else { return }
                self.video.display(frame)
            }
        }
        c.onAudio = { [weak self, weak c] sr, ch, pcm in
            guard let self, let c, self.client === c, self.sessionID == sid else { return }
            self.audio.enqueue(sampleRate: sr, channels: ch, pcm16LE: pcm)
        }
        c.queue.async { c.join(endpoint, code: cleanCode) }; code = ""
        poll = Timer.scheduledTimer(withTimeInterval: 1.0/30, repeats: true) { [weak self] _ in self?.input() }
    }
    private func stopPoll() {
        poll?.invalidate(); poll = nil
    }
    func disconnect() {
        sessionID &+= 1
        mailbox?.markEnded()
        mailbox = nil
        keys.removeAll(); held = 0; stopPoll()
        audio.stop()
        video.displayLayer.flushAndRemoveImage()
        if let c = client { c.queue.async { c.input(0, [0,0,0,0]); c.close() } }; client = nil; connected = false; connecting = false; sessionEnded = true; status = L.t("Disconnected", "Отключено")
    }
    func release() { keys.removeAll(); if let c = client { c.queue.async { c.input(0, [0,0,0,0]) } }; held = 0 }
    func input() {
        guard let c = client else { stopPoll(); return }
        if sessionEnded { stopPoll(); return }
        guard window?.isKeyWindow == true else { if held != 0 || !keys.isEmpty { release() }; return }
        var bits: UInt64 = 0
        let mapping: [UInt16: Int] = [49:0,36:0,53:1,15:2,3:3,12:6,14:7,6:8,7:9,35:10,48:11,123:12,126:13,124:14,125:15]
        for key in keys { if let i = mapping[key] { bits |= 1 << i } }
        var axes = [Double(keys.contains(2) ? 1 : 0) - Double(keys.contains(0) ? 1 : 0), Double(keys.contains(13) ? 1 : 0) - Double(keys.contains(1) ? 1 : 0), 0, 0]
        for controller in GCController.controllers() { guard let p = controller.extendedGamepad else { continue }
            let buttons: [GCControllerButtonInput?] = [p.buttonA,p.buttonB,p.buttonX,p.buttonY,p.leftThumbstickButton,p.rightThumbstickButton,p.leftShoulder,p.rightShoulder,p.leftTrigger,p.rightTrigger,p.buttonMenu,p.buttonOptions,p.dpad.left,p.dpad.up,p.dpad.right,p.dpad.down]
            for (i, b) in buttons.enumerated() where b?.isPressed == true { bits |= 1 << i }
            let pad = [p.leftThumbstick.xAxis.value,p.leftThumbstick.yAxis.value,p.rightThumbstick.xAxis.value,p.rightThumbstick.yAxis.value].map(Double.init)
            for i in 0..<4 where abs(pad[i]) > abs(axes[i]) { axes[i] = pad[i] }
        }
        held = bits | (axes.contains(where: { abs($0)>0.05 }) ? 1 << 63 : 0)
        c.queue.async { c.input(bits, axes) }
    }
    deinit { browser?.cancel(); poll?.invalidate() }
}

final class RemoteVideoSurface: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    weak var model: RemoteModel?
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor; displayLayer.videoGravity = .resizeAspect; layer?.addSublayer(displayLayer) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func layout() { super.layout(); displayLayer.frame = bounds }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); model?.window = window; window?.makeFirstResponder(self) }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); super.mouseDown(with: event) }
    override func keyDown(with event: NSEvent) { guard !event.modifierFlags.contains(.command) else { model?.release(); super.keyDown(with: event); return }; model?.keys.insert(event.keyCode) }
    override func keyUp(with event: NSEvent) { model?.keys.remove(event.keyCode) }
    override func flagsChanged(with event: NSEvent) { if event.modifierFlags.contains(.command) { model?.release() }; super.flagsChanged(with: event) }
    func display(_ pixel: CVPixelBuffer) {
        var format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format) == noErr, let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] { attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true }
        if displayLayer.status == .failed { displayLayer.flush() }; displayLayer.enqueue(sample)
    }
}
struct RemoteVideo: NSViewRepresentable {
    @ObservedObject var model: RemoteModel
    func makeNSView(context: Context) -> RemoteVideoSurface { model.video.model = model; return model.video }
    func updateNSView(_ nsView: RemoteVideoSurface, context: Context) {}
}
struct RemoteJoinView: View {
    @ObservedObject var model: RemoteModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(L.t("Join over local network", "Присоединиться по локальной сети"), systemImage: "network").font(.title2.bold())
                Spacer()
                if model.connecting {
                    Button(L.t("Cancel Connection", "Отменить подключение")) { model.disconnect() }
                } else if model.connected {
                    Button {
                        model.audioMuted.toggle()
                    } label: {
                        Image(systemName: model.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .help(model.audioMuted ? L.t("Unmute audio", "Включить звук") : L.t("Mute audio", "Выключить звук"))
                    Button(L.t("Disconnect", "Отключиться")) { model.disconnect() }
                }
            }
            if !model.connected {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $model.connectMode) {
                        Text(L.t("Discovered Macs", "Найденные Mac")).tag(RemoteModel.ConnectMode.discovered)
                        Text(L.t("Enter Address", "Ввести адрес")).tag(RemoteModel.ConnectMode.manual)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    .onChange(of: model.connectMode) { _, _ in model.inputError = nil }

                    HStack(spacing: 10) {
                        if model.connectMode == .discovered {
                            Picker(L.t("Host", "Хост"), selection: $model.selected) {
                                if model.hosts.isEmpty {
                                    Text(L.t("Searching local network…", "Поиск в локальной сети…")).tag("")
                                } else {
                                    Text(L.t("Choose a Mac…", "Выберите Mac…")).tag("")
                                    ForEach(model.hosts, id: \.endpoint.debugDescription) { host in
                                        Text(RemoteModel.displayName(for: host.endpoint)).tag(host.endpoint.debugDescription)
                                    }
                                }
                            }.frame(maxWidth: 360)
                        } else {
                            TextField(L.t("LAN IP:port (e.g. 192.168.1.10:42420)", "Локальный IP:порт (напр. 192.168.1.10:42420)"), text: $model.address)
                                .frame(maxWidth: 360)
                        }
                        SecureField(L.t("6-digit code", "Код из 6 цифр"), text: $model.code)
                            .frame(width: 140)
                            .onSubmit { if !model.connecting { model.join() } }
                        Button(L.t("Join", "Присоединиться")) { model.join() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.connecting)
                    }
                    if let err = model.inputError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            ZStack {
                RemoteVideo(model: model)
                if let preview = model.preview { Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit) }
                if !model.connected {
                    VStack(spacing: 8) {
                        Image(systemName: "display.2").font(.system(size: 48))
                        Text(L.t("Your host's game appears here", "Здесь появится игра хоста"))
                    }.foregroundStyle(.white.opacity(0.7))
                }
            }.frame(minHeight: 340).aspectRatio(16/9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))

            HStack {
                Text(model.status).font(.callout).foregroundStyle(model.connected ? .green : .secondary)
                Spacer()
            }
            DisclosureGroup(L.t("Connection stats & controls", "Статистика и управление"), isExpanded: $model.showDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    if !model.stats.isEmpty {
                        Text(model.stats).font(.system(.caption, design: .monospaced))
                    }
                    Text(L.t("No game, keys or firmware needed. Video + stereo audio. WASD: left stick · arrows: D-pad · Space/Enter: south · Esc: east · Q/E: L1/R1. Mouse stays local.",
                             "Игра, ключи и прошивка не нужны. Видео и стереозвук. WASD: левый стик · стрелки: крестовина · Пробел/Enter: south · Esc: east · Q/E: L1/R1. Мышь остаётся локальной."))
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 4)
            }
        }.padding(20).frame(minWidth: 880, minHeight: 600)
    }
}
final class RemoteWindow: NSWindowController, NSWindowDelegate {
    static var shared: RemoteWindow?
    let model = RemoteModel()
    static func show() { if shared == nil { shared = RemoteWindow() }; shared?.showWindow(nil); shared?.window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled,.closable,.resizable,.miniaturizable], backing: .buffered, defer: false)
        super.init(window: w); w.title = L.t("Native Tactics · Join", "Native Tactics · Присоединиться"); w.contentView = NSHostingView(rootView: RemoteJoinView(model: model)); w.delegate = self; w.center(); model.window = w; model.browse()
    }
    required init?(coder: NSCoder) { fatalError() }
    func windowDidResignKey(_ notification: Notification) { model.release() }
    func windowWillClose(_ notification: Notification) { model.disconnect(); model.browser?.cancel(); GCController.stopWirelessControllerDiscovery(); RemoteWindow.shared = nil }
}

/// Low-latency stereo PCM player for LAN Remote Play (message type 22).
/// Caps queued buffers to 6 (~120 ms) so audio latency never drifts behind video.
final class RemoteAudioPlayer {
    private let queue = DispatchQueue(label: "nativetactics.remote.audio")
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var currentRate = 0
    private var currentChannels = 0
    private var inFlight = 0
    private var muted = false

    func setMuted(_ m: Bool) {
        queue.async {
            self.muted = m
            self.player?.volume = m ? 0 : 1
        }
    }

    func stop() {
        queue.async {
            self.player?.stop()
            self.engine?.stop()
            self.engine = nil
            self.player = nil
            self.format = nil
            self.currentRate = 0
            self.currentChannels = 0
            self.inFlight = 0
        }
    }

    func enqueue(sampleRate: Int, channels: Int, pcm16LE: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.muted else { return }
            guard self.inFlight < 6 else { return }
            if self.engine == nil || self.currentRate != sampleRate || self.currentChannels != channels {
                self.player?.stop()
                self.engine?.stop()
                guard let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(channels)) else { return }
                let eng = AVAudioEngine()
                let node = AVAudioPlayerNode()
                eng.attach(node)
                eng.connect(node, to: eng.mainMixerNode, format: fmt)
                do {
                    try eng.start()
                    node.volume = self.muted ? 0 : 1
                    node.play()
                    self.engine = eng
                    self.player = node
                    self.format = fmt
                    self.currentRate = sampleRate
                    self.currentChannels = channels
                    self.inFlight = 0
                } catch {
                    return
                }
            }
            guard let fmt = self.format, let node = self.player else { return }
            let frameCount = pcm16LE.count / (channels * 2)
            guard frameCount > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frameCount)) else { return }
            buf.frameLength = AVAudioFrameCount(frameCount)
            guard let chData = buf.floatChannelData else { return }
            let scale: Float = 1.0 / 32768.0
            pcm16LE.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for f in 0..<frameCount {
                    for c in 0..<channels {
                        chData[c][f] = Float(Int16(littleEndian: samples[f * channels + c])) * scale
                    }
                }
            }
            self.inFlight += 1
            node.scheduleBuffer(buf) { [weak self] in
                self?.queue.async {
                    if let s = self, s.inFlight > 0 { s.inFlight -= 1 }
                }
            }
        }
    }
}
