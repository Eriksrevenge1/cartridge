// Wwise's streams as the Switch's games carry them, decoded without another program: a RIFF file of Opus (codec 0x3039, the Switch's own framing; 0x3041, Wwise's) through
// macOS's decoder, or of Platinum ADPCM (0x8311: 2 header samples and a nibble each after, worked out by vgmstream). Music.swift chooses among them.
import Accelerate
import AVFoundation
import Foundation

enum WEM {
    /// Its first bytes say 48 kHz in a codec decoded here, stereo or, but for the Switch's own Opus, surround (Star Fox's songs), whose front left and right are taken
    static func known(_ d: Data) -> Bool {
        guard d.count >= 28, d.prefix(4) == Data("RIFF".utf8), d.subdata(in: 8..<16) == Data("WAVEfmt ".utf8) else { return false }
        let b = [UInt8](d.prefix(28))
        let codec = Int(b[20]) | Int(b[21]) << 8
        return (codec == 0x3039 && b[22] == 2 || [0x3041, 0x8311].contains(codec) && (2...6).contains(b[22])) && b[23] == 0 && Int(b[24]) | Int(b[25]) << 8 | Int(b[26]) << 16 == 48000
    }
    /// How long it is, from its first 64 bytes and its size
    static func length(_ d: Data, size: Int) -> Double? {
        guard known(d), d.count >= 48 else { return nil }
        let b = [UInt8](d)
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        if u16(20) != 0x8311 { return Double(u16(44) | u16(46) << 16) / 48000 }
        let block = u16(32), frame = block / u16(22)
        return frame > 5 ? Double(size / block * (2 + (frame - 5) * 2)) / 48000 : nil
    }
    /// Songs' names by their Wwise stream's number: the games name none. Xenoblade Chronicles: Definitive Edition's, from TwitchPlaysPokemon's musicLibrary
    static let names: [(id: Int, name: String)] = [
        (1040189021, "Gaur Plain"),
        (242696794, "Bionis' Shoulder"),
        (148957989, "Bionis' Shoulder (Night)"),
        (179046185, "Time to Fight! (Bionis' Shoulder)"),
        (120228955, "Fogbeasts"),
        (106152103, "Gran Dell"),
        (756172798, "Gran Dell (Night)"),
        (932109089, "Engage the Enemy"),
        (319256271, "A Tragic Decision"),
        (556621459, "Zanza the Divine"),
        (986743606, "Colony 9"),
        (788057035, "Colony 9 (Night)"),
        (670188534, "Time to Fight!"),
        (264353584, "Tephra Cave"),
        (1027703067, "Gaur Plain (Night)"),
        (383625790, "In the Refugee Camp"),
        (971450303, "An Obstacle in Our Path"),
        (436915415, "Satorl Marsh (Night)"),
        (999473895, "Forest of the Nopon"),
        (229055338, "Forest of the Nopon (Night)"),
        (379716318, "Frontier Village"),
        (473996177, "Eryth Sea"),
        (327513560, "Eryth Sea (Night)"),
        (890738225, "Visions of the Future"),
        (609746701, "Valak Mountain"),
        (683759796, "Valak Mountain (Night)"),
        (875040931, "Sword Valley"),
        (80754017, "Sword Valley (Night)"),
        (35398692, "Galahad Fortress"),
        (182959614, "You Will Know Our Names"),
        (1034881634, "The Fallen Land"),
        (766332243, "The Fallen Land (Night)"),
        (683084963, "Hidden Machina Village"),
        (822330264, "Mechanical Rhythm"),
        (328698473, "Agniratha, Mechonis Capital"),
        (860449910, "Agniratha (Night)"),
        (495219187, "Central Factory"),
        (117014926, "Irregular Bound"),
        (408798060, "Bionis' Interior (Pulse)"),
        (915984883, "The End Lies Ahead"),
        (137527001, "Zanza's World"),
    ]

    /// The first seconds of it after any silence it starts with
    static func decode(_ d: Data, seconds: Double) -> AVAudioPCMBuffer? {
        guard known(d) else { return nil }
        let b = [UInt8](d)
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        var at = 12, fmt = 0..<0, data = 0..<0, sizes = 0..<0
        while at + 8 <= b.count {
            let r = at + 8..<min(b.count, at + 8 + u32(at + 4))
            switch String(decoding: b[at..<at + 4], as: UTF8.self) { case "fmt ": fmt = r; case "seek": sizes = r; case "data": data = r; default: break }
            if !data.isEmpty { break }
            at = r.upperBound
        }
        guard !data.isEmpty, fmt.count >= 24 else { return nil }
        let want = Int((seconds + 15) * 48000)   // room for the silence cut off the start
        var pcm: AVAudioPCMBuffer?
        switch u16(fmt.lowerBound) {
        case 0x3041:   // the packets one after the other, their sizes in "seek"
            var packets: [Range<Int>] = [], p = data.lowerBound
            for i in stride(from: sizes.lowerBound, to: sizes.upperBound - 1, by: 2) {
                let n = u16(i)
                guard n > 0, p + n <= data.upperBound, packets.count * 960 < want else { break }
                packets.append(p..<p + n); p += n
            }
            pcm = u16(fmt.lowerBound + 2) == 2 ? opus(b, packets) : front(b, packets)
        case 0x3039:   // after a seek table, each packet with its size and the coder's check value, big-endian
            guard fmt.count >= 40 else { return nil }
            var packets: [Range<Int>] = [], p = data.lowerBound + u32(fmt.lowerBound + 0x24)
            while p + 8 < data.upperBound, packets.count * 960 < want {
                let n = Int(b[p]) << 24 | Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
                guard n > 0, p + 8 + n <= data.upperBound else { break }
                packets.append(p + 8..<p + 8 + n); p += 8 + n
            }
            pcm = opus(b, packets)
        default: pcm = platinum(b, data, channels: u16(fmt.lowerBound + 2), block: u16(fmt.lowerBound + 12), want: want)
        }
        return pcm.flatMap { trimmed($0, seconds: seconds) }
    }
    /// Music rather than a scene's effects, an ambience or a layer that is mostly silent: long and loud enough, few quiet seconds, and its sound in notes, not spread
    /// over the spectrum as wind or water is (spectral flatness) nor all in the bass as an engine's or a room's rumble is (the share from 400 Hz up)
    static func song(_ b: AVAudioPCMBuffer) -> Bool { let m = measure(b); return m.seconds >= 40 && m.level > -30 && m.quiet < 0.1 && m.flatness < 0.1 && m.high > 0.15 }

    /// Good enough for a track the player steps to: not a short sting, near silence or a rumble
    static func playable(_ b: AVAudioPCMBuffer) -> Bool { let m = measure(b); return m.seconds >= 20 && m.level > -45 && m.quiet < 0.6 && m.high > 0.05 }

    static func measure(_ b: AVAudioPCMBuffer) -> (seconds: Double, level: Double, quiet: Double, flatness: Double, high: Double) {
        let n = Int(b.frameLength), rate = Int(b.format.sampleRate)
        guard let ch = b.floatChannelData, n > rate else { return (0, -120, 1, 1, 0) }
        var quiet = 0, total = 0.0, flat: [Double] = [], high: [Double] = []
        let size = 4096, half = size / 2
        guard let fft = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else { return (0, -120, 1, 1, 0) }
        defer { vDSP_destroy_fftsetup(fft) }
        var window = [Float](repeating: 0, count: size); vDSP_hann_window(&window, vDSP_Length(size), 0)
        for s in stride(from: 0, to: n - rate, by: rate) {
            var r: Float = 0; vDSP_rmsqv(ch[0] + s, 1, &r, vDSP_Length(rate)); total += Double(r * r)
            if r < 0.003 { quiet += 1; continue }
            var x = [Float](repeating: 0, count: size), re = [Float](repeating: 0, count: half), im = re, power = re
            vDSP_vmul(ch[0] + s, 1, window, 1, &x, 1, vDSP_Length(size))
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
                var c = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &c, 1, vDSP_Length(half)) }
                vDSP_fft_zrip(fft, &c, 1, 12, FFTDirection(FFT_FORWARD)); vDSP_zvmags(&c, 1, &power, 1, vDSP_Length(half))
            } }
            let band = power[9..<430].map { Double($0) + 1e-9 }   // 100 Hz to 5 kHz
            high.append(band[25...].reduce(0, +) / band.reduce(0, +))
            flat.append(exp(band.reduce(0) { $0 + log($1) } / Double(band.count)) / (band.reduce(0, +) / Double(band.count)))
        }
        let secs = n / rate
        return (Double(n) / Double(rate), 10 * log10(total / Double(secs) + 1e-12), Double(quiet) / Double(secs), flat.isEmpty ? 1 : flat.sorted()[flat.count / 2], high.isEmpty ? 0 : high.sorted()[high.count / 2])
    }

    // MARK: the codecs

    private static func buffer(_ frames: Int) -> AVAudioPCMBuffer? {
        guard frames > 0, let f = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2), let o = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        o.frameLength = AVAudioFrameCount(frames); return o
    }
    /// A surround packet holds a packet for each stream, the front left and right's first (RFC 7845, 5.1.1.2), with its length after its first byte (RFC 6716, appendix B)
    private static func front(_ b: [UInt8], _ packets: [Range<Int>]) -> AVAudioPCMBuffer? {
        var out: [UInt8] = [], ranges: [Range<Int>] = []
        for p in packets {
            guard p.count > 3, b[p.lowerBound] & 3 == 0 else { return nil }   // one frame a packet, as opus()
            var at = p.lowerBound + 1, n = Int(b[at]); at += 1
            if n >= 252 { n += 4 * Int(b[at]); at += 1 }
            guard at + n <= p.upperBound else { return nil }
            let start = out.count
            out.append(b[p.lowerBound]); out += b[at..<at + n]; ranges.append(start..<out.count)
        }
        return opus(out, ranges)
    }
    private static func opus(_ b: [UInt8], _ packets: [Range<Int>]) -> AVAudioPCMBuffer? {
        // 20 ms packets, the only ones seen: one frame (the byte's low bits 0) of 960 samples
        guard let first = packets.first, b[first.lowerBound] & 3 == 0, [3, 1].contains(Int(b[first.lowerBound] >> 3) & 3), let largest = packets.map(\.count).max() else { return nil }
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: 2,
                                            mBitsPerChannel: 0, mReserved: 0)
        guard let from = AVAudioFormat(streamDescription: &d), let out = buffer(packets.count * 960), let conv = AVAudioConverter(from: from, to: out.format) else { return nil }
        let chunk = AVAudioCompressedBuffer(format: from, packetCapacity: 1, maximumPacketSize: largest)
        var i = 0, error: NSError?
        let status = conv.convert(to: out, error: &error) { _, state in
            guard i < packets.count else { state.pointee = .endOfStream; return nil }
            let p = packets[i]; i += 1
            b.withUnsafeBytes { chunk.data.copyMemory(from: $0.baseAddress! + p.lowerBound, byteCount: p.count) }
            chunk.byteLength = UInt32(p.count); chunk.packetCount = 1
            chunk.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.count))
            state.pointee = .haveData; return chunk
        }
        return status != .error && out.frameLength > 0 ? out : nil
    }
    /// [step index][nibble] → the step and the next index: 8 steps a row and their negatives, doubling a row
    private static let steps: [[(Int, Int)]] = (0..<12).map { k in
        let up: [(Int, Int)] = k == 0 ? [(0, 0), (1, 0), (2, 0), (3, 0), (5, 1), (7, 1), (10, 2), (14, 2)]
            : zip([1, 3, 5, 7, 10, 14, 20, 28], k == 1 ? [0, 1, 1, 1, 2, 2, 3, 3] : [k - 1, k, k, k, k + 1, k + 1, k + 2, k + 2]).map { ($0 << (k - 1), min(11, $1)) }
        return up.reversed().map { (-$0.0, $0.1) } + up
    }
    private static func platinum(_ b: [UInt8], _ data: Range<Int>, channels: Int, block: Int, want: Int) -> AVAudioPCMBuffer? {
        let frame = block / channels
        guard frame > 5 else { return nil }
        let per = 2 + (frame - 5) * 2, frames = min(data.count / (frame * channels), want / per + 1)
        guard let out = buffer(frames * per), let dst = out.floatChannelData else { return nil }
        for f in 0..<frames { for c in 0..<2 {
            let p = data.lowerBound + (f * channels + c) * frame
            func s16(_ o: Int) -> Int { Int(Int16(bitPattern: UInt16(b[o]) | UInt16(b[o + 1]) << 8)) }
            var h2 = s16(p), h1 = s16(p + 2), k = min(11, Int(b[p + 4])), s = f * per
            dst[c][s] = Float(h2) / 32768; dst[c][s + 1] = Float(h1) / 32768; s += 2
            for i in 0..<per - 2 {
                let e = steps[k][Int(b[p + 5 + i / 2] >> (i & 1 == 0 ? 0 : 4)) & 15]
                let v = max(-32768, min(32767, e.0 + 2 * h1 - h2))
                k = e.1; h2 = h1; h1 = v; dst[c][s] = Float(v) / 32768; s += 1
            }
        } }
        return out
    }
    private static func trimmed(_ b: AVAudioPCMBuffer, seconds: Double) -> AVAudioPCMBuffer? {
        guard let src = b.floatChannelData else { return nil }
        let n = Int(b.frameLength)
        var start = 0
        while start < n, abs(src[0][start]) < 0.002, abs(src[1][start]) < 0.002 { start += 1 }
        guard let out = buffer(min(n - start, Int(seconds * 48000))), let dst = out.floatChannelData else { return nil }
        for c in 0..<2 { (dst[c]).update(from: src[c] + start, count: Int(out.frameLength)) }
        return out
    }
}

/// Star Fox's data.zip (docs/reference/shaders.md, LZ4-chained zip members): its members' names are hashes, and its Wwise streams are the ones kept as they are
/// (not in LZ4 chunks), so one is read without unpacking
enum ViperZip {
    static func streams(_ rom: RomImage, _ zip: RomImage.File) -> [(offset: UInt64, size: Int, id: String)] {
        func u(_ d: [UInt8], _ o: Int, _ n: Int) -> UInt64 { (0..<n).reduce(0) { $0 | UInt64(d[o + $1]) << (8 * UInt64($1)) } }
        let tail = min(zip.size, 66_000)
        guard let t = rom.read(at: zip.offset + zip.size - tail, count: Int(tail)).map([UInt8].init), t.count > 120,
              let end = stride(from: t.count - 22, through: 0, by: -1).first(where: { u(t, $0, 4) == 0x06054b50 }) else { return [] }
        var size = u(t, end + 12, 4), at = u(t, end + 16, 4)
        if let e64 = stride(from: end - 56, through: 0, by: -1).first(where: { u(t, $0, 4) == 0x06064b50 }) { size = u(t, e64 + 40, 8); at = u(t, e64 + 48, 8) }   // a zip over 4 GB
        guard size < 256 << 20, at + size <= zip.size, let d = rom.read(at: zip.offset + at, count: Int(size)).map([UInt8].init), d.count == Int(size) else { return [] }
        var out: [(offset: UInt64, size: Int, id: String)] = [], p = 0
        while p + 46 <= d.count, u(d, p, 4) == 0x02014b50 {
            var stored = u(d, p + 20, 4), full = u(d, p + 24, 4), local = u(d, p + 42, 4)
            let name = Int(u(d, p + 28, 2)), extra = Int(u(d, p + 30, 2)), note = Int(u(d, p + 32, 2))
            var q = p + 46 + name
            let stop = min(d.count, q + extra)
            while q + 4 <= stop {   // the zip64 field: those of the three that do not fit above (this zip writes the sizes there for every member), in this order
                let end = min(stop, q + 4 + Int(u(d, q + 2, 2)))
                if u(d, q, 2) == 1 {
                    var v = q + 4
                    func next(_ x: inout UInt64) { if x == 0xffffffff, v + 8 <= end { x = u(d, v, 8); v += 8 } }
                    next(&full); next(&stored); next(&local)
                }
                q = end
            }
            if stored == full, u(d, p + 10, 2) == 0, full >= UInt64(MusicFinder.sizes.lowerBound), full <= UInt64(MusicFinder.sizes.upperBound), let h = rom.read(at: zip.offset + local, count: 30).map([UInt8].init), h.count == 30 {
                let start = zip.offset + local + 30 + u(h, 26, 2) + u(h, 28, 2)
                if rom.read(at: start, count: 4) == Data("RIFF".utf8) { out.append((start, Int(full), String(decoding: d[p + 46..<min(d.count, p + 46 + name)], as: UTF8.self))) }
            }
            p += 46 + name + extra + note
        }
        return out
    }
}
