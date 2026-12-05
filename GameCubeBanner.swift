import CryptoKit
import Foundation

/// Replaces texture pixels in the pinned UNEO template. The Wii menu retains the
/// template's layouts, animation, texture formats, IMET sizes and audio.
struct GameCubeBanner {
    private var icon: [UInt8]
    private var banner: [UInt8]
    private let prefix: [UInt8]
    private let sound: Data
    private static let archiveOffset = 1600

    init?(template: Data) {
        let start = Self.archiveOffset
        guard template.count > start,
              SHA256.hash(data: template.dropFirst(start)).map({ String(format: "%02x", $0) }).joined()
                == "e0d13554b7ffac4d4abe53a336875043376a9726bc05f66853f3bccba7eb9158" else { return nil }
        prefix = Array(template.prefix(1728))
        // Only the exact hashed archive above reaches these template-specific offsets.
        icon = Self.unpack(template, at: 439184, count: 61888)
        banner = Self.unpack(template, at: 1728, count: 1445824)
        sound = template.subdata(in: 467056..<1980208)
    }

    private static func unpack(_ bytes: Data, at offset: Int, count: Int) -> [UInt8] {
        var output = [UInt8]()
        output.reserveCapacity(count)
        var read = offset + 40 // IMD5, LZ77 and LZ10 headers
        while output.count < count {
            let flags = Int(bytes[read])
            read += 1
            for bit in (0..<8).reversed() where output.count < count {
                if flags & (1 << bit) == 0 {
                    output.append(bytes[read])
                    read += 1
                } else {
                    let pair = Int(bytes[read]) * 256 + Int(bytes[read + 1])
                    read += 2
                    let distance = (pair & 4095) + 1
                    for _ in 0..<(3 + (pair >> 12)) { output.append(output[output.count - distance]) }
                }
            }
        }
        return output
    }

    private static func word(_ n: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) }
    }

    private static func wrap(_ data: [UInt8]) -> [UInt8] {
        var stream: [UInt8] = [76, 90, 55, 55, 16] + word(data.count).reversed().prefix(3)
        var last = [Int](repeating: -4097, count: 65536)
        var pos = 0
        while pos < data.count {
            let flags = stream.count
            stream.append(0)
            for bit in (0..<8).reversed() where pos < data.count {
                var length = 0
                var distance = 0
                if pos + 2 < data.count {
                    let key = ((Int(data[pos]) * 251 + Int(data[pos+1])) * 251 + Int(data[pos+2])) & 65535
                    let match = last[key]
                    last[key] = pos
                    distance = pos - match
                    if distance <= 4096 {
                        while length < 18 && pos + length < data.count && data[match+length] == data[pos+length] {
                            length += 1
                        }
                    }
                }
                if length >= 3 {
                    stream[flags] |= 1 << bit
                    let token = (length - 3) << 12 | (distance - 1)
                    stream += [UInt8(token >> 8), UInt8(truncatingIfNeeded: token)]
                    pos += length
                } else {
                    stream.append(data[pos])
                    pos += 1
                }
            }
        }
        while !stream.count.isMultiple(of: 4) { stream.append(0) }
        return Array("IMD5".utf8) + word(stream.count) + Array(repeating: 0, count: 8)
            + Array(Insecure.MD5.hash(data: stream)) + stream
    }

    private struct Art {
        let pixels: [SIMD3<Int>]
        init?(_ disc: Data) {
            guard disc.count >= 32 + 96*32*2,
                  ["BNR1", "BNR2"].contains(String(decoding: disc.prefix(4), as: UTF8.self)) else { return nil }
            var pixels = [SIMD3<Int>](repeating: .zero, count: 96*32)
            for y in 0..<32 {
                for x in 0..<96 {
                    let i = 32 + 2 * (((y/4)*24 + x/4)*16 + (y%4)*4 + x%4)
                    let v = Int(disc[i]) << 8 | Int(disc[i+1])
                    if v & 0x8000 != 0 {
                        pixels[y*96+x] = SIMD3((v>>10)&31, (v>>5)&31, v&31) &* 255 / 31
                    } else {
                        let alpha = (v>>12)&7
                        pixels[y*96+x] = (SIMD3((v>>8)&15, (v>>4)&15, v&15) &* (17*alpha) &+ 20*(7-alpha)) / 7
                    }
                }
            }
            self.pixels = pixels
        }

        func sample(x: Int, y: Int, width: Int, height: Int) -> SIMD3<Int> {
            let sx = max(0, min(95*256, (2*x+1)*96*128/width-128))
            let sy = max(0, min(31*256, (2*y+1)*32*128/height-128))
            let left = sx/256, right = min(95,left+1), top = sy/256, bottom = min(31,top+1)
            func row(_ j: Int) -> SIMD3<Int> {
                (pixels[j*96+left] &* (256-sx%256) &+ pixels[j*96+right] &* (sx%256)) / 256
            }
            return (row(top) &* (256-sy%256) &+ row(bottom) &* (sy%256)) / 256
        }
    }

    private static func paint(_ raw: inout [UInt8], at offset: Int, width: Int, height: Int,
                              pixel: (Int, Int) -> SIMD3<Int>) {
        for y in 0..<height {
            for x in 0..<width {
                let rgb = pixel(x, y)
                let tile = ((y/4)*((width+3)/4) + x/4)*64
                let pos = offset + tile + ((y%4)*4 + x%4)*2
                raw[pos] = 255
                raw[pos+1] = UInt8(rgb.x)
                raw[pos+32] = UInt8(rgb.y)
                raw[pos+33] = UInt8(rgb.z)
            }
        }
    }

    func make(from disc: Data) -> Data? {
        guard let art = Art(disc) else { return nil }
        var icon = self.icon, banner = self.banner
        let dark = art.pixels.reduce(SIMD3<Int>.zero, &+) / (96*32*4) &+ 10
        Self.paint(&icon, at: 1216+64, width: 120, height: 90) { x,y in
            (25..<65).contains(y) ? art.sample(x: x, y: y-25, width: 120, height: 40) : dark
        }
        icon.replaceSubrange(45504..<61888, with: repeatElement(0, count: 16384))
        Self.paint(&banner, at: 4928+64, width: 512, height: 512) { _,_ in dark }
        banner.replaceSubrange(1053952..<1069440, with: repeatElement(0, count: 15488))
        Self.paint(&banner, at: 1069440+64, width: 588, height: 159) { x,y in
            (55..<532).contains(x) ? art.sample(x: x-55, y: y, width: 477, height: 159) : dark
        }
        var output = Data(prefix)
        func append(_ bytes: Data, node: Int) {
            while !output.count.isMultiple(of: 16) { output.append(0) }
            let fields = Self.word(output.count-Self.archiveOffset) + Self.word(bytes.count)
            let index = Self.archiveOffset + 32 + node*12 + 4
            output.replaceSubrange(index..<index+8, with: fields)
            output.append(bytes)
        }
        append(Data(Self.wrap(banner)), node: 2)
        append(Data(Self.wrap(icon)), node: 3)
        append(sound, node: 4)
        return output
    }
}
