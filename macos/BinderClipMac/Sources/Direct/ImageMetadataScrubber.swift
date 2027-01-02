import Foundation

/// Byte-level metadata scrubber for JPEG/PNG/GIF/WebP, ported from bgwastu/cleancopy (MIT).
/// Preserves pixels, animation frames, and ICC/Adobe color profiles.
enum ImageMetadataScrubber {
    static func scrub(_ data: Data, mimeType: String) -> Data {
        let bytes = [UInt8](data)
        let result: [UInt8]?
        switch mimeType.lowercased() {
        case "image/jpeg": result = scrubJPEG(bytes)
        case "image/png": result = scrubPNG(bytes)
        case "image/gif": result = scrubGIF(bytes)
        case "image/webp": result = scrubWebP(bytes)
        default: result = nil
        }
        return result.map { Data($0) } ?? data
    }

    private static func scrubJPEG(_ input: [UInt8]) -> [UInt8]? {
        var i = 0
        guard input.count >= 4, input[0] == 0xff, input[1] == 0xd8 else { return nil }
        var out: [UInt8] = [0xff, 0xd8]
        i = 2
        var pendingMarker: UInt8?
        while true {
            let code: UInt8
            if let m = pendingMarker {
                code = m; pendingMarker = nil
            } else {
                guard i < input.count, input[i] == 0xff else { return nil }
                i += 1
                while i < input.count, input[i] == 0xff { i += 1 }
                guard i < input.count else { return nil }
                code = input[i]; i += 1
            }
            if code == 0xd9 {
                out.append(contentsOf: [0xff, 0xd9])
                return out
            }
            guard code != 0x00, code != 0xd8 else { return nil }
            if code == 0x01 || (0xd0...0xd7).contains(code) {
                out.append(contentsOf: [0xff, code])
                continue
            }
            guard i + 2 <= input.count else { return nil }
            let length = (Int(input[i]) << 8) | Int(input[i + 1])
            guard length >= 2, i + length <= input.count else { return nil }
            let payload = input[(i + 2)..<(i + length)]
            let isICC = code == 0xe2 && payload.starts(with: Array("ICC_PROFILE\0".utf8))
            let isAdobe = code == 0xee && payload.starts(with: Array("Adobe".utf8))
            let isMetadata = code == 0xfe || ((0xe0...0xef).contains(code) && !isICC && !isAdobe)
            if !isMetadata {
                out.append(contentsOf: [0xff, code, input[i], input[i + 1]])
                out.append(contentsOf: payload)
            }
            i += length
            if code == 0xda {
                while i < input.count {
                    let b = input[i]; i += 1
                    if b != 0xff {
                        out.append(b)
                    } else {
                        while i < input.count, input[i] == 0xff { i += 1 }
                        guard i < input.count else { return nil }
                        let next = input[i]; i += 1
                        if next == 0x00 || (0xd0...0xd7).contains(next) {
                            out.append(contentsOf: [0xff, next])
                        } else {
                            pendingMarker = next
                            break
                        }
                    }
                }
            }
        }
    }

    private static let preservedPNGChunks: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "sBIT", "bKGD", "pHYs", "acTL", "fcTL", "fdAT",
    ]

    private static func scrubPNG(_ input: [UInt8]) -> [UInt8]? {
        let sig: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        guard input.count >= 8, Array(input[0..<8]) == sig else { return nil }
        var out = sig
        var i = 8
        while i + 12 <= input.count {
            let length = (Int(input[i]) << 24) | (Int(input[i + 1]) << 16) | (Int(input[i + 2]) << 8) | Int(input[i + 3])
            guard length >= 0, i + 12 + length <= input.count else { return nil }
            let name = String(bytes: input[(i + 4)..<(i + 8)], encoding: .ascii) ?? ""
            if preservedPNGChunks.contains(name) {
                out.append(contentsOf: input[i..<(i + 12 + length)])
            }
            i += 12 + length
            if name == "IEND" { return length == 0 ? out : nil }
        }
        return nil
    }

    private static func scrubGIF(_ input: [UInt8]) -> [UInt8]? {
        guard input.count >= 13 else { return nil }
        let magic = String(bytes: input[0..<6], encoding: .ascii) ?? ""
        guard magic == "GIF87a" || magic == "GIF89a" else { return nil }
        var out = Array(input[0..<13])
        var i = 13
        if input[10] & 0x80 != 0 {
            let table = 3 * (1 << (Int(input[10] & 0x07) + 1))
            guard i + table <= input.count else { return nil }
            out.append(contentsOf: input[i..<(i + table)])
            i += table
        }
        func copySubBlocks(keep: Bool) -> Bool {
            while i < input.count {
                let sz = Int(input[i]); i += 1
                guard i + sz <= input.count else { return false }
                if keep {
                    out.append(UInt8(sz))
                    out.append(contentsOf: input[i..<(i + sz)])
                }
                i += sz
                if sz == 0 { return true }
            }
            return false
        }
        while i < input.count {
            let marker = input[i]; i += 1
            if marker == 0x3b { out.append(marker); return out }
            if marker == 0x2c {
                guard i + 9 <= input.count else { return nil }
                out.append(marker)
                out.append(contentsOf: input[i..<(i + 9)])
                let local = input[i + 8]; i += 9
                if local & 0x80 != 0 {
                    let table = 3 * (1 << (Int(local & 0x07) + 1))
                    guard i + table <= input.count else { return nil }
                    out.append(contentsOf: input[i..<(i + table)])
                    i += table
                }
                guard i < input.count else { return nil }
                out.append(input[i]); i += 1
                if !copySubBlocks(keep: true) { return nil }
            } else if marker == 0x21 {
                guard i + 2 <= input.count else { return nil }
                let label = input[i]; let sz = Int(input[i + 1]); i += 2
                guard i + sz <= input.count else { return nil }
                let data = input[i..<(i + sz)]; i += sz
                let appID = String(bytes: data, encoding: .ascii) ?? ""
                let keep = label == 0xf9 || label == 0x01 || (label == 0xff && (appID == "NETSCAPE2.0" || appID == "ANIMEXTS1.0"))
                if keep {
                    out.append(contentsOf: [marker, label, UInt8(sz)])
                    out.append(contentsOf: data)
                }
                if sz != 0, !copySubBlocks(keep: keep) { return nil }
            } else {
                return nil
            }
        }
        return nil
    }

    private static let preservedWebPChunks: Set<String> = ["VP8X", "VP8 ", "VP8L", "ALPH", "ANIM", "ANMF", "ICCP"]

    private static func scrubWebP(_ input: [UInt8]) -> [UInt8]? {
        guard input.count >= 12,
              input[0..<4].elementsEqual("RIFF".utf8),
              input[8..<12].elementsEqual("WEBP".utf8) else { return nil }
        let total = Int(input[4]) | (Int(input[5]) << 8) | (Int(input[6]) << 16) | (Int(input[7]) << 24)
        let containerSize = min(input.count, total + 8)
        guard containerSize >= 12 else { return nil }
        var out = Array(input[0..<12])
        var i = 12
        while i + 8 <= containerSize {
            let name = String(bytes: input[i..<(i + 4)], encoding: .ascii) ?? ""
            let size = Int(input[i + 4]) | (Int(input[i + 5]) << 8) | (Int(input[i + 6]) << 16) | (Int(input[i + 7]) << 24)
            let padded = size + (size & 1)
            guard size >= 0, i + 8 + padded <= containerSize else { return nil }
            if preservedWebPChunks.contains(name) {
                var chunk = Array(input[i..<(i + 8 + padded)])
                if name == "VP8X", size == 10 { chunk[8] &= 0xf3 } // Clear EXIF and XMP flags.
                out.append(contentsOf: chunk)
            }
            i += 8 + padded
        }
        let newSize = UInt32(out.count - 8)
        out[4] = UInt8(newSize & 0xff)
        out[5] = UInt8((newSize >> 8) & 0xff)
        out[6] = UInt8((newSize >> 16) & 0xff)
        out[7] = UInt8((newSize >> 24) & 0xff)
        return out
    }
}
