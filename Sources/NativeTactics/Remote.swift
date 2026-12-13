import Foundation
import Network
import VideoToolbox
import CoreMedia
import CoreImage
import AppKit
import SwiftUI
import GameController
import Security
import CryptoKit
import RemoteWire

enum RemoteProtocol {
    static let maxMessage = 4 * 1024 * 1024
    static func u64(_ n: UInt64) -> Data { var b = n.bigEndian; return Data(bytes: &b, count: 8) }
    static func number(_ data: Data) -> UInt64 { data.reduce(0) { ($0 << 8) | UInt64($1) } }
    static func random() -> [UInt8] { var b = [UInt8](repeating: 0, count: 32); precondition(SecRandomCopyBytes(kSecRandomDefault, 32, &b) == errSecSuccess); return b }
    static let version = Data("nativetactics-v2".utf8)
    // LAN v2 hosts already strip these control bytes from the displayed guest name.
    static let guestAudioPrefix = Data([0x1e, 0x1f, 0x1b, 0x1e])
    static func guestNameField(_ name: String) -> Data {
        var bytes = Data(name.utf8.prefix(64 - guestAudioPrefix.count))
        while String(data: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return guestAudioPrefix + bytes
    }
    static func mac(_ key: Data, _ data: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }
    static func equal(_ a: Data, _ b: Data) -> Bool { guard a.count == b.count else { return false }; var d: UInt8 = 0; for (x,y) in zip(a,b) { d |= x ^ y }; return d == 0 }
    static func salt(_ hp: Data, _ gp: Data, _ hn: Data, _ gn: Data) -> Data { Data(SHA256.hash(data: version + Data("HG".utf8) + hp + gp + hn + gn)) }
    static func commitment(_ nonce: Data, _ hp: Data, _ gp: Data, _ bit: UInt8, _ round: UInt8, host: Bool) -> Data { mac(nonce, (host ? hp + gp : gp + hp) + Data([bit,round,host ? 72 : 71])) }
    static func keys(_ secret: Data, _ salt: Data) -> [UInt8] {
        ["h2g-enc","h2g-mac","g2h-enc","g2h-mac"].flatMap { label in Array(HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: Data(label.utf8), outputByteCount: 32).withUnsafeBytes { Data($0) }) }
    }
    static func confirm(_ keys: [UInt8], _ transcript: Data, host: Bool) -> Data { mac(Data(keys[(host ? 32 : 96)..<(host ? 64 : 128)]), Data((host ? "confirm-H" : "confirm-G").utf8) + Data(SHA256.hash(data: transcript))) }
    // Microseconds; nonnegative signed CMTime range, checked before any decoder allocation.
    static func timestamp(_ data: Data) -> Int64? { guard data.count == 8, let t = Int64(exactly: number(data)), t >= 0 else { return nil }; return t }
    static func allowedEndpoint(_ endpoint: NWEndpoint?) -> Bool {
        guard let endpoint, case .hostPort(let host, _) = endpoint else { return false }
        switch host { case .ipv4(let ip): return rw_lan(ip.debugDescription) == 1
        case .ipv6(let ip): return rw_lan(ip.debugDescription) == 1
        default: return false }
    }
    static func frame(_ body: Data) -> Data { var n = UInt32(body.count).bigEndian; var d = Data(bytes: &n, count: 4); d.append(body); return d }
    static func seal(_ key: [UInt8], _ seq: UInt64, _ body: Data) -> Data? {
        var out = [UInt8](repeating: 0, count: body.count + 41)
        let n = body.withUnsafeBytes { rw_seal(key, seq, $0.bindMemory(to: UInt8.self).baseAddress, body.count, &out) }
        return n > 0 ? Data(out.prefix(n)) : nil
    }
    static func open(_ key: [UInt8], _ seq: UInt64, _ body: Data) -> Data? {
        guard body.count >= 42 && body.count <= maxMessage else { return nil }
        var out = [UInt8](repeating: 0, count: body.count)
        let n = body.withUnsafeBytes { rw_open(key, seq, $0.bindMemory(to: UInt8.self).baseAddress, body.count, &out) }
        return n > 0 ? Data(out.prefix(n)) : nil
    }
    static let names = ["south", "east", "west", "north", "l3", "r3", "l1", "r1", "l2", "r2", "menu", "view", "left", "up", "right", "down", "touchpad"]
    static func input(buttons: UInt64, sticks: [Double]) -> Data {
        var data = u64(buttons & 0x1ffff)
        for i in 0..<4 { let v = i < sticks.count && sticks[i].isFinite ? sticks[i] : 0; var axis = Int16(max(-1, min(1, v)) * 32767).bigEndian; data.append(Data(bytes: &axis, count: 2)) }
        return data
    }
    static func encodeAudio(sampleRate: Int, channels: Int, pcm: Data) -> Data {
        var d = Data(capacity: 6 + pcm.count)
        var sr = UInt32(clamping: sampleRate).bigEndian
        d.append(Data(bytes: &sr, count: 4))
        d.append(UInt8(clamping: channels))
        d.append(0)
        d.append(pcm)
        return d
    }
    static func parseAudio(_ data: Data) -> (sampleRate: Int, channels: Int, pcm: Data)? {
        guard data.count >= 8 else { return nil }
        let sr = Int(number(data.prefix(4)))
        let ch = Int(data[data.startIndex + 4])
        guard sr >= 8000 && sr <= 96000 && (ch == 1 || ch == 2) else { return nil }
        let pcm = Data(data.dropFirst(6))
        guard !pcm.isEmpty && pcm.count <= 65536 && pcm.count % (ch * 2) == 0 else { return nil }
        return (sr, ch, pcm)
    }
    static func tests(_ check: (String, Bool) -> Void) {
        let hp = Data([4] + Array(repeating: UInt8(7), count: 64)), gp = Data([4] + Array(repeating: UInt8(9), count: 64)), hn = Data(0..<32), gn = Data(32..<64)
        let nonce = [UInt8](0..<32), salt = salt(hp,gp,hn,gn), secret = [UInt8](repeating: 42, count: 32)
        var cSalt = [UInt8](repeating: 0, count: 32); rw_salt(Array(hp),Array(gp),Array(hn),Array(gn),&cSalt)
        check("remote C / CryptoKit transcript salt", Data(cSalt) == salt)
        for host in [true,false] { var c = [UInt8](repeating: 0,count: 32); rw_commit(nonce,Array(hp),Array(gp),1,19,host ? 1 : 0,&c); check("remote C / Swift commitment role \(host)", Data(c) == commitment(Data(nonce),hp,gp,1,19,host: host)) }
        let k = keys(Data(secret),salt); var ck = [UInt8](repeating:0,count:128); rw_keys(secret,Array(salt),&ck)
        check("remote C / CryptoKit HKDF keys", ck == k && Set(stride(from: 0,to:128,by:32).map { Data(k[$0..<$0+32]) }).count == 4)
        let transcript = frame(Data([1,2])+hp+hn)+frame(Data([2,2])+gp+gn)
        for host in [true,false] { var c = [UInt8](repeating:0,count:32); rw_confirm(k,Array(transcript),transcript.count,host ? 1 : 0,&c); check("remote C / Swift key confirmation \(host)", Data(c) == confirm(k,transcript,host:host)) }
        check("remote timestamp zero / signed max", timestamp(u64(0)) == 0 && timestamp(u64(UInt64(Int64.max))) == Int64.max)
        check("remote timestamp overflow rejects", timestamp(u64(UInt64(Int64.max)+1)) == nil && timestamp(u64(UInt64.max)) == nil)
        for ip in ["8.8.8.8","2001:4860:4860::8888","::ffff:8.8.8.8"] { check("remote Bonjour resolved public policy \(ip)", !allowedEndpoint(.hostPort(host: NWEndpoint.Host(ip),port:80))) }
        for ip in ["192.168.0.2","::ffff:192.168.0.2","fe80::1%en0","fd01::1","::1"] { check("remote Bonjour resolved LAN policy \(ip)", allowedEndpoint(.hostPort(host:NWEndpoint.Host(ip),port:80))) }
        check("remote unresolved Bonjour fails closed", !allowedEndpoint(.service(name:"untrusted",type:"_nativetactics._tcp",domain:"local",interface:nil)))
        let plain = Data([16]) + input(buttons: 2, sticks: [1, -1, 0.5, 0])
        let sealed = seal(Array(k[64..<128]), 1, plain)!
        check("remote encrypted roundtrip", open(Array(k[64..<128]), 1, sealed) == plain)
        check("remote replay rejection", open(Array(k[64..<128]), 2, sealed) == nil)
        var damaged = sealed; damaged[12] ^= 1
        check("remote HMAC damage rejection", open(Array(k[64..<128]), 1, damaged) == nil)
        check("remote direction separation", open(Array(k[0..<64]), 1, sealed) == nil)
        check("remote zero sequence rejection", seal(Array(k[0..<64]), 0, plain) == nil)
        check("remote size cap", open(Array(k[0..<64]), 1, Data(repeating: 0, count: maxMessage + 1)) == nil)
        check("remote framing network endian", Array(frame(Data([1,2])).prefix(4)) == [0,0,0,2])
        check("remote public address rejected", rw_lan("8.8.8.8") == 0 && rw_lan("2001:4860:4860::8888") == 0)
        check("remote LAN allowlist", ["127.0.0.1","10.0.0.1","172.16.0.1","192.168.0.2","169.254.1.2","::1","fe80::1%en0","fd01::1"].allSatisfy { (ip: String) in rw_lan(ip) == 1 })
        check("remote public adjacent rejected", ["172.15.0.1","172.32.0.1","192.169.1.1","fc00::1","0.0.0.0"].allSatisfy { (ip: String) in rw_lan(ip) == 0 })
        let name = "Гость 🎮"
        let nameField = guestNameField(name)
        let legacyDisplayName = String(decoding: nameField, as: UTF8.self)
            .components(separatedBy: .controlCharacters).joined()
        check("remote capability fits v2 hello and is invisible to the legacy host",
              ([UInt8](nameField.prefix(4)) == [0x1e, 0x1f, 0x1b, 0x1e]) &&
              (Data([2, 2]) + gp + gn + nameField).count <= 163 && legacyDisplayName == name)
        let longName = guestNameField(String(repeating: "Г", count: 29) + "🎮")
        check("remote guest name fits v2 without splitting a UTF-8 scalar",
              longName.count <= 64 && String(data: longName.dropFirst(4), encoding: .utf8) == String(repeating: "Г", count: 29))
        let audioPCM = Data([0x00, 0x10, 0xFF, 0xEF, 0x01, 0x02, 0x03, 0x04])
        let audioPkt = encodeAudio(sampleRate: 48000, channels: 2, pcm: audioPCM)
        if let parsed = parseAudio(audioPkt) {
            check("remote audio packet roundtrip", parsed.sampleRate == 48000 && parsed.channels == 2 && parsed.pcm == audioPCM)
        } else {
            check("remote audio packet roundtrip", false)
        }
        check("remote audio invalid header rejected",
              parseAudio(Data([0, 0, 0, 0, 2, 0, 1, 2, 3, 4])) == nil &&
              parseAudio(encodeAudio(sampleRate: 48000, channels: 6, pcm: audioPCM)) == nil &&
              parseAudio(encodeAudio(sampleRate: 48000, channels: 2, pcm: Data([1, 2, 3]))) == nil)
    }
}

final class RemoteClient {
    let queue = DispatchQueue(label: "nativetactics.guest")
    var connection: NWConnection?
    var incoming = Data(), keys = [UInt8](), hn = [UInt8](), gn = [UInt8]()
    var ephemeral: P256.KeyAgreement.PrivateKey?, hp = Data(), gp = Data(), transcript = Data(), roundNonce = Data(), peerCommit = Data()
    var round: UInt8 = 0, phase = 0, pendingBytes = 0
    var pingToken: UInt64 = 0, pingDeadline: UInt64 = 0, lastPing: UInt64 = 0
    var heldButtons: UInt64 = 0, heldSticks = [Double](repeating:0,count:4)
    var code = "", tx: UInt64 = 0, rx: UInt64 = 0
    var networkDiagnostic = ""
    var paired = false, ended = false, error: String?, frames = 0, keyframes = 0, bytes = 0, inputs = 0, rtt = 0.0
    var started = Date(), pairedAt = Date(), lastVideo = Date(), lastRequest = Date.distantPast
    var timer: DispatchSourceTimer?, decoder: VTDecompressionSession?, format: CMVideoFormatDescription?, parameterSets = Data()
    var onFrame: ((CVPixelBuffer) -> Void)?, onAudio: ((Int, Int, Data) -> Void)?, onChange: (() -> Void)?, onPaired: (() -> Void)?
    var saveFrame: String?, savedFrame = false, decodeErrors = 0
    var keyframeTimes: [Double] = []
    func join(_ endpoint: NWEndpoint, code: String) {
        self.code = code; started = Date(); ended = false
        let params = NWParameters.tcp; params.includePeerToPeer = false
        let c = NWConnection(to: endpoint, using: params); connection = c
        c.stateUpdateHandler = { [weak self] state in guard let self else { return }
            switch state { case .ready:
                // Includes Bonjour: inspect the connected numeric path before receiving/sending handshake bytes.
                guard RemoteProtocol.allowedEndpoint(c.currentPath?.remoteEndpoint) else { self.fail("non-LAN resolved endpoint rejected"); return }; self.receive(c)
            case .waiting(let error): self.networkDiagnostic = "waiting: " + error.localizedDescription
            case .failed(let error): self.networkDiagnostic = error.localizedDescription; self.fail("connection failed")
            case .cancelled: if !self.ended { self.fail("disconnected") }
            default: break }
        }; c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in if let self, !self.paired && !self.ended { self.fail("pairing rejected or timed out") } }
    }
    func fail(_ reason: String) { if ended { return }; error = reason; close() }
    func close() {
        ended = true; paired = false; timer?.cancel(); timer = nil; connection?.cancel(); connection = nil
        if let decoder { VTDecompressionSessionInvalidate(decoder) }; decoder = nil; keys = []; ephemeral = nil; code = ""; transcript = Data(); roundNonce = Data(); onChange?()
    }
    func send(_ data: Data) {
        guard let c = connection, !ended else { return }
        let n = data.count + 4
        guard n <= 65536 && pendingBytes <= 65536 - n else { fail("send budget exceeded"); return }
        pendingBytes += n
        var completed = false
        c.send(content: RemoteProtocol.frame(data), completion: .contentProcessed { [weak self] error in
            guard let self, self.connection === c else { return }; completed = true; self.pendingBytes -= n; if error != nil { self.fail("send failed") }
        })
        queue.asyncAfter(deadline: .now()+3) { [weak self] in if let self, self.connection === c, !completed { self.fail("send deadline") } }
    }
    func secure(_ type: UInt8, _ payload: Data = Data()) {
        guard paired else { return }
        guard payload.count + 46 <= 65536 - pendingBytes else { fail("control reserve exceeded"); return }
        guard let data = RemoteProtocol.seal(Array(keys[64..<128]), tx+1, Data([type]) + payload) else { fail("message cap"); return }; tx += 1; send(data)
    }
    func input(_ buttons: UInt64, _ sticks: [Double]) { heldButtons = buttons; heldSticks = sticks; repeatInput() }
    func repeatInput() { secure(16, RemoteProtocol.input(buttons: heldButtons, sticks: heldSticks)); if paired { inputs += 1 } }
    func activate() {
        ephemeral = nil; code = ""; transcript = Data(); roundNonce = Data(); paired = true; pairedAt = Date(); lastVideo = Date(); secure(19)
        let t = DispatchSource.makeTimerSource(queue: queue); t.schedule(deadline: .now(), repeating: .milliseconds(250))
        t.setEventHandler { [weak self] in guard let self, self.paired else { return }
            let now = DispatchTime.now().uptimeNanoseconds / 1000
            if self.pingToken != 0 && now >= self.pingDeadline { self.fail("heartbeat timeout"); return }
            if self.pingToken == 0 && now-self.lastPing >= 1000000 { self.pingToken = now; self.pingDeadline = now+3000000; self.lastPing = now; self.secure(18,RemoteProtocol.u64(now)) }
            self.repeatInput(); if Date().timeIntervalSince(self.lastVideo) > 2 { self.requestKeyframe() }; self.onChange?()
        }; timer = t; t.resume(); onPaired?(); onChange?()
    }
    func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, err in
            guard let self, !self.ended else { return }
            if let data { self.bytes += data.count; self.incoming.append(data)
                while self.incoming.count >= 4 {
                    let n = Int(RemoteProtocol.number(self.incoming.prefix(4)))
                    if n < 1 || n > RemoteProtocol.maxMessage || (!self.paired && n > 256) { self.fail("message size violation"); return }
                    if self.incoming.count < n + 4 { break }
                    let body = Data(self.incoming.dropFirst(4).prefix(n)); self.incoming = Data(self.incoming.dropFirst(n + 4)); self.message(body)
                    if self.ended { return }
                }
            }
            if complete || err != nil { self.fail(self.paired ? "disconnected" : "pairing rejected"); return }; self.receive(c)
        }
    }
    func message(_ data: Data) {
        if !paired {
            if data.first == 4 { fail("pairing rejected"); return }
            if phase == 0 && data.count == 99 && data[0] == 1 && data[1] == 2 {
                hp = data.subdata(in:2..<67); hn = Array(data.suffix(32)); gn = RemoteProtocol.random()
                do { let key = P256.KeyAgreement.PrivateKey(); ephemeral = key; gp = key.publicKey.x963Representation
                    let peer = try P256.KeyAgreement.PublicKey(x963Representation: hp), shared = try key.sharedSecretFromKeyAgreement(with: peer)
                    keys = RemoteProtocol.keys(shared.withUnsafeBytes { Data($0) },RemoteProtocol.salt(hp,gp,Data(hn),Data(gn)))
                } catch { fail("ECDH rejected"); return }
                let hello = Data([2,2])+gp+Data(gn)+RemoteProtocol.guestNameField(Host.current().localizedName ?? "Guest")
                transcript = RemoteProtocol.frame(data)+RemoteProtocol.frame(hello); phase = 1; send(hello); return
            }
            if phase == 1 && data.count == 34 && data[0] == 6 && data[1] == round {
                peerCommit = data.subdata(in:2..<34); roundNonce = Data(RemoteProtocol.random()); transcript += RemoteProtocol.frame(data)
                let bit = UInt8(((Int(code) ?? 0) >> Int(round)) & 1)
                let commitment = Data([7,round])+RemoteProtocol.commitment(roundNonce,hp,gp,bit,round,host:false)
                transcript += RemoteProtocol.frame(commitment); phase = 2; send(commitment); return
            }
            if phase == 2 && data.count == 34 && data[0] == 8 && data[1] == round {
                let bit = UInt8(((Int(code) ?? 0) >> Int(round)) & 1)
                guard RemoteProtocol.equal(peerCommit,RemoteProtocol.commitment(Data(data.suffix(32)),hp,gp,bit,round,host:true)) else { fail("passkey rejected"); return }
                transcript += RemoteProtocol.frame(data); let reveal = Data([9,round])+roundNonce; transcript += RemoteProtocol.frame(reveal); round += 1; phase = round == 20 ? 3 : 1; send(reveal); return
            }
            if phase == 3 && data.count == 33 && data[0] == 3 {
                guard RemoteProtocol.equal(Data(data.suffix(32)),RemoteProtocol.confirm(keys,transcript,host:true)) else { fail("host confirmation rejected"); return }
                transcript += RemoteProtocol.frame(data); let confirm = Data([10])+RemoteProtocol.confirm(keys,transcript,host:false); transcript += RemoteProtocol.frame(confirm); phase = 4; send(confirm); return
            }
            if phase == 4 && data.count == 33 && data[0] == 11 {
                guard RemoteProtocol.equal(Data(data.suffix(32)),RemoteProtocol.confirm(keys,transcript,host:true)) else { fail("ready confirmation rejected"); return }; activate(); return
            }
            fail("handshake rejected"); return
        }
        guard let plain = RemoteProtocol.open(Array(keys[0..<64]), rx + 1, data), let type = plain.first else { fail("authentication or replay rejected"); return }; rx += 1
        let body = Data(plain.dropFirst())
        switch type {
        case 17: video(body)
        case 18: if body.count == 8 { secure(21, body) } else { fail("ping length") }
        case 21: if body.count == 8 { let t = RemoteProtocol.number(body); let now = DispatchTime.now().uptimeNanoseconds / 1000; if t == pingToken && pingToken != 0 && t <= now { rtt = Double(now - t) / 1000; pingToken = 0 } else { fail("pong token rejected") } } else { fail("pong length") }
        case 22: if let a = RemoteProtocol.parseAudio(body) { onAudio?(a.sampleRate, a.channels, a.pcm) }
        default: fail("unknown message")
        }
    }
    func requestKeyframe() { if Date().timeIntervalSince(lastRequest) > 0.5 { lastRequest = Date(); secure(19) } }
    func video(_ data: Data) {
        guard data.count >= 13, let timestamp = RemoteProtocol.timestamp(Data(data.prefix(8))) else { fail("video header or timestamp"); return }
        let sn = Int(RemoteProtocol.number(data.subdata(in: 8..<10))), pn = Int(RemoteProtocol.number(data.subdata(in: 10..<12)))
        guard sn > 0 && pn > 0 && sn <= 4096 && pn <= 4096 && 12 + sn + pn < data.count else { fail("video parameter cap"); return }
        let sets = data.subdata(in: 12..<(12+sn+pn)); let sps = [UInt8](sets.prefix(sn)), pps = [UInt8](sets.dropFirst(sn))
        if format == nil || sets != parameterSets {
            if let decoder { VTDecompressionSessionInvalidate(decoder) }; decoder = nil
            var newFormat: CMFormatDescription?
            let status = sps.withUnsafeBufferPointer { sp in pps.withUnsafeBufferPointer { pp in
                var pointers: [UnsafePointer<UInt8>] = [sp.baseAddress!, pp.baseAddress!]; var sizes = [sn, pn]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: &pointers, parameterSetSizes: &sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &newFormat)
            }}
            guard status == noErr, let newFormat, CMVideoFormatDescriptionGetDimensions(newFormat).width <= 1920, CMVideoFormatDescriptionGetDimensions(newFormat).height <= 1080 else { fail("video format rejected"); return }
            format = newFormat; parameterSets = sets
            var callback = VTDecompressionOutputCallbackRecord(decompressionOutputCallback: { ref, _, status, _, image, _, _ in
                guard let ref else { return }; let me = Unmanaged<RemoteClient>.fromOpaque(ref).takeUnretainedValue()
                if status == noErr, let image { me.queue.async { me.decoded(image) } } else { me.queue.async { me.decodeErrors += 1; me.requestKeyframe() } }
            }, decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:]]
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: newFormat, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary, outputCallback: &callback, decompressionSessionOut: &decoder) == noErr else { fail("decoder unavailable"); return }
        }
        let nal = Data(data.dropFirst(12+sn+pn)); var i = 0, key = false
        while i + 4 <= nal.count { let n = Int(RemoteProtocol.number(nal.subdata(in: i..<i+4))); i += 4; guard n > 0 && i + n <= nal.count else { fail("NAL length"); return }; if nal[i] & 31 == 5 { key = true }; i += n }
        guard i == nal.count else { fail("NAL trailing bytes"); return }; if key { keyframes += 1; keyframeTimes.append(Double(RemoteProtocol.number(data.prefix(8)))/1000000) }
        var block: CMBlockBuffer?; guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: nal.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: nal.count, flags: 0, blockBufferOut: &block) == noErr, let block else { return }
        _ = nal.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: nal.count) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: timestamp, timescale: 1000000), decodeTimeStamp: .invalid)
        var size = nal.count, sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample, let decoder else { return }
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback], frameRefcon: nil, infoFlagsOut: nil)
        if status != noErr { decodeErrors += 1; requestKeyframe() }; lastVideo = Date()
    }
    func decoded(_ pixel: CVPixelBuffer) {
        guard !ended else { return }; frames += 1
        if !savedFrame, keyframes > 0, let saveFrame {
            do { let ci = CIImage(cvPixelBuffer: pixel); try CIContext().writePNGRepresentation(of: ci, to: URL(fileURLWithPath: saveFrame), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()); savedFrame = true } catch { fail("frame PNG failed") }
        }; onFrame?(pixel)
    }
    func stats() -> [String: Any] { let seconds = max(0.001, Date().timeIntervalSince(pairedAt)); return ["paired": paired, "frames": frames, "keyframes": keyframes, "keyframeMaxGapMs": zip(keyframeTimes,keyframeTimes.dropFirst()).map { ($1-$0)*1000 }.max() ?? 0, "fps": Double(frames)/seconds, "kbps": Double(bytes)*8/seconds/1000, "rtt_ms": rtt, "inputs": inputs, "savedFrame": savedFrame, "decodeErrors": decodeErrors, "networkDiagnostic": networkDiagnostic, "error": error as Any? ?? NSNull()] }
    deinit { if let decoder { VTDecompressionSessionInvalidate(decoder) } }
}

enum RemoteCLI {
    static func run(_ args: [String]) -> Int32 {
        func val(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0+1 < args.count ? args[$0+1] : nil } }
        if args.contains("--remote-self-test") { var count = 0, failed = 0; RemoteProtocol.tests { name, ok in count += 1; if !ok { failed += 1 }; print("\(ok ? "PASS" : "FAIL") \(name)") }; print("remote self-test: \(count-failed)/\(count)"); return failed == 0 ? 0 : 1 }
        guard let address = val("--remote-join"), let split = address.lastIndex(of: ":"), let port = UInt16(address[address.index(after: split)...]), port > 0 else { print("--remote-join requires numeric LAN host:port"); return 64 }
        let host = String(address[..<split]).trimmingCharacters(in: CharacterSet(charactersIn: "[]")); guard rw_lan(host) == 1 else { print("non-LAN address rejected"); return 64 }
        let code = val("--code") ?? val("--code-file").flatMap { try? String(contentsOfFile: $0, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard code.count == 6 && code.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let seconds = Double(val("--seconds") ?? "5"), seconds > 0 && seconds <= 300 else { print("six-digit code and --seconds 0..300 required"); return 64 }
        var script: [[String: Any]] = []
        if let path = val("--input-script") { guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], items.count <= 10000 else { print("invalid input script"); return 64 }; script = items }
        let client = RemoteClient(); client.saveFrame = val("--save-frame")
        client.onPaired = {
            for item in script { let delay = max(0, (item["t_ms"] as? Double ?? 0)/1000); var bits = (item["buttons"] as? NSNumber)?.uint64Value ?? 0
                if let names = item["buttons"] as? [String] { for name in names { if let i = RemoteProtocol.names.firstIndex(of: name) { bits |= 1 << i } } }
                let buttons = bits, sticks = item["sticks"] as? [Double] ?? [0,0,0,0]
                client.queue.asyncAfter(deadline: .now() + delay) { if client.paired { client.input(buttons, sticks) } }
            }
        }
        client.queue.async { client.join(.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!), code: code) }
        let deadline = Date().addingTimeInterval(seconds + 12)
        var done = false, result: [String: Any] = [:], success = false
        while !done && Date() < deadline {
            client.queue.sync { if client.ended || (client.paired && Date().timeIntervalSince(client.pairedAt) >= seconds) { result = client.stats(); success = client.paired && client.frames > 0 && (client.saveFrame == nil || client.savedFrame); client.close(); done = true } }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        if !done { client.queue.sync { client.fail("CLI timeout"); result = client.stats() } }
        if let path = val("--stats-json"), let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]) { try? data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        print(success ? "[stm-remote] guest PASS frames=\(result["frames"] ?? 0)" : "[stm-remote] rejected / failed: \(result["error"] ?? "no frames")")
        return success ? 0 : 1
    }
}
