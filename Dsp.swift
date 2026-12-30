import AVFoundation

// Same math as Dsp.java
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z: (Float, Float, Float, Float) = (0, 0, 0, 0)
    mutating func set(_ B0: Double, _ B1: Double, _ B2: Double, _ A0: Double, _ A1: Double, _ A2: Double) {
        b0 = Float(B0/A0); b1 = Float(B1/A0); b2 = Float(B2/A0); a1 = Float(A1/A0); a2 = Float(A2/A0)
    }
    mutating func peak(_ f: Double, _ db: Double) {
        let A = pow(10, db/40), w = 2 * Double.pi * f / 44100, al = sin(w) / (2 * 1.41)
        set(1 + al*A, -2*cos(w), 1 - al*A, 1 + al/A, -2*cos(w), 1 - al/A)
    }
    mutating func lowShelf(_ f: Double, _ slope: Double, _ db: Double) {
        let A = pow(10, db/40), w = 2 * Double.pi * f / 44100, c = cos(w)
        let al = sin(w)/2 * ((A + 1/A) * (1/slope - 1) + 2).squareRoot()
        let s = 2 * A.squareRoot() * al
        set(A*((A+1) - (A-1)*c + s), 2*A*((A-1) - (A+1)*c), A*((A+1) - (A-1)*c - s),
            (A+1) + (A-1)*c + s, -2*((A-1) + (A+1)*c), (A+1) + (A-1)*c - s)
    }
    mutating func run(_ x: Float, _ right: Bool) -> Float {
        let y = b0*x + (right ? z.2 : z.0) + 1e-18
        let s0 = b1*x - a1*y + (right ? z.3 : z.1), s1 = b2*x - a2*y
        if right { z.2 = s0; z.3 = s1 } else { z.0 = s0; z.1 = s1 }
        return y
    }
}
final class Delay {
    var buf: [Float]; var p = 0; var store: Float = 0
    init(_ n: Int) { buf = [Float](repeating: 0, count: n) }
    func advance() { p += 1; if p == buf.count { p = 0 } }
    func comb(_ x: Float, _ fb: Float) -> Float {
        let y = buf[p]; store = y*0.65 + store*0.35 + 1e-18; buf[p] = x + store*fb; advance(); return y
    }
    func allpass(_ x: Float) -> Float { let b = buf[p]; buf[p] = x + b*0.5; advance(); return b - x }
}
final class Dsp {
    static let shared = Dsp()
    let lock = NSLock()
    var volume: Float = 0.8, curVol: Float = 0.8
    var bass: Float = 0, headroom: Float = 1, anyEq = false, eqOn = true
    var echoOn = false, delay = 26460, feedback: Float = 0.35, echoMix: Float = 0.35
    var reverbOn = false, room: Float = 0.5, reverbMix: Float = 0.25
    var bands = [Biquad](repeating: Biquad(), count: 10)
    var shelf = Biquad()
    var echo = [Float](repeating: 0, count: 44100 * 4)
    var echoPos = 0
    let combs = [0, 23].map { s in [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617].map { Delay($0 + s) } }
    let alls = [0, 23].map { s in [556, 441, 341, 225].map { Delay($0 + s) } }

    func apply(_ o: [String: Any]) {
        func n(_ k: String, _ d: Double) -> Double { (o[k] as? NSNumber)?.doubleValue ?? d }
        lock.lock(); defer { lock.unlock() }
        volume = Float(n("volume", 80) / 100)
        eqOn = o["eqOn"] as? Bool ?? true
        let g = (o["eq"] as? [NSNumber])?.map { $0.doubleValue } ?? []
        let bs = n("bass", 0)
        var top = bs; anyEq = false
        let freq: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        for i in 0..<10 {
            let v = eqOn && i < g.count ? g[i] : 0
            bands[i].peak(freq[i], v)
            top = max(top, v)
            if abs(v) > 0.01 { anyEq = true }
        }
        shelf.lowShelf(90, 0.7, bs)
        bass = Float(bs)
        headroom = Float(pow(10, -(top * 0.75) / 20))
        echoOn = o["echoOn"] as? Bool ?? false
        delay = Int(44100 * max(10, min(1500, n("delay", 300))) / 1000) * 2
        feedback = Float(max(0, min(0.9, n("feedback", 35) / 100)))
        echoMix = Float(n("echoMix", 35) / 100)
        reverbOn = o["reverbOn"] as? Bool ?? false
        room = Float(n("room", 50) / 100)
        reverbMix = Float(n("reverbMix", 25) / 100)
    }
    func limit(_ x: Float) -> Float {
        let a = abs(x)
        if a <= 0.8 { return x }
        let y = 0.8 + 0.2 * tanh((a - 0.8) / 0.2)
        return x < 0 ? -y : y
    }
    func clamp(_ x: Float) -> Float { max(-1, min(1, x)) }
    func echoed(_ x: Float) -> Float {
        var r = echoPos - delay
        if r < 0 { r += echo.count }
        let d = echo[r]
        echo[echoPos] = x + d*feedback + 1e-18
        echoPos += 1; if echoPos >= echo.count { echoPos = 0 }
        return clamp(x + d*echoMix)
    }
    // caller holds lock
    func process(_ l: inout Float, _ r: inout Float) {
        let useBass = bass > 0.01
        if useBass { l = shelf.run(l, false); r = shelf.run(r, true) }
        if anyEq { for i in 0..<10 { l = bands[i].run(l, false); r = bands[i].run(r, true) } }
        if useBass || anyEq { l = limit(l * headroom); r = limit(r * headroom) }
        if echoOn { l = echoed(l); r = echoed(r) }
        if reverbOn {
            let x = (l + r) * 0.015, fb = 0.70 + 0.28 * room
            var a: Float = 0, b: Float = 0
            for k in 0..<8 { a += combs[0][k].comb(x, fb); b += combs[1][k].comb(x, fb) }
            for k in 0..<4 { a = alls[0][k].allpass(a); b = alls[1][k].allpass(b) }
            let wet = reverbMix * 3, dry = 1 - reverbMix * 0.4
            l = clamp(l*dry + a*wet); r = clamp(r*dry + b*wet)
        }
        curVol += (volume - curVol) * 0.001
        l *= curVol; r *= curVol
    }
}

final class Player {
    let engine = AVAudioEngine()
    let pcm: AVAudioPCMBuffer
    var pos = 0, isPlaying = false
    var onEnd: (() -> Void)?
    var duration: Double { Double(pcm.frameLength) / 44100 }
    var currentTime: Double {
        get { Double(pos) / 44100 }
        set { pos = max(0, min(Int(pcm.frameLength), Int(newValue * 44100))) }
    }
    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: input)) != nil,
              let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: min(2, file.processingFormat.channelCount)),
              let conv = AVAudioConverter(from: file.processingFormat, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(input.frameLength) * 44100 / file.processingFormat.sampleRate) + 4096)
        else { return nil }
        var fed = false
        conv.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return input
        }
        pcm = out
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else { return nil }
        let node = AVAudioSourceNode(format: stereo) { [weak self] _, _, frames, list in
            let outs = UnsafeMutableAudioBufferListPointer(list)
            guard let self = self, let src = self.pcm.floatChannelData, outs.count > 1,
                  let L = outs[0].mData?.assumingMemoryBound(to: Float.self),
                  let R = outs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let right = self.pcm.format.channelCount > 1 ? 1 : 0, total = Int(self.pcm.frameLength)
            let d = Dsp.shared
            d.lock.lock(); defer { d.lock.unlock() }
            for i in 0..<Int(frames) {
                var l: Float = 0, r: Float = 0
                if self.isPlaying && self.pos < total {
                    l = src[0][self.pos]; r = src[right][self.pos]; self.pos += 1
                    if self.pos == total {
                        self.isPlaying = false
                        DispatchQueue.main.async { self.onEnd?() }
                    }
                }
                d.process(&l, &r)
                L[i] = l; R[i] = r
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: stereo)
    }
    func play() {
        if pos >= Int(pcm.frameLength) { pos = 0 }
        if !engine.isRunning { try? engine.start() }
        isPlaying = engine.isRunning
    }
    func pause() { isPlaying = false; engine.pause() }
    func stop() { isPlaying = false; engine.stop() }
}
