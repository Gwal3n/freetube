import Foundation

/// Reads a downloaded stream's length from its MP4 boxes.
///
/// AVFoundation reports a doubled duration for some adaptive DASH files while their samples end at
/// the real length, so the length comes from the structure the way NewPipe reads it: a fragmented
/// file ends with its last `tfdt` decode time plus the durations of the samples after it, and a
/// plain file reports its length in `mvhd`.
nonisolated enum MP4DurationReader {
    /// Seconds, or nil when the boxes cannot be read.
    static func seconds(of url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? Int64(handle.seekToEnd()), size > 8 else { return nil }

        var offset: Int64 = 0
        var moovRange: (start: Int64, end: Int64)?
        var lastMoofRange: (start: Int64, end: Int64)?
        while offset + 8 <= size {
            guard let head = try? read(handle, at: offset, count: 8), head.count == 8 else { break }
            let declared = head.uint32(at: 0)
            var headerSize = 8
            var boxSize = Int64(declared)
            if declared == 1 {
                guard let large = try? read(handle, at: offset + 8, count: 8), large.count == 8 else { break }
                boxSize = Int64(bitPattern: large.uint64(at: 0))
                headerSize = 16
            } else if declared == 0 {
                boxSize = size - offset
            }
            guard boxSize >= Int64(headerSize), offset + boxSize <= size else { break }
            let type = head.string(at: 4, length: 4)
            if type == "moov", moovRange == nil { moovRange = (offset + Int64(headerSize), offset + boxSize) }
            if type == "moof" { lastMoofRange = (offset + Int64(headerSize), offset + boxSize) }
            offset += boxSize
        }

        // `moov` holds the timescale and, for a plain file, the length itself.
        guard let moovRange,
              moovRange.end > moovRange.start,
              moovRange.end - moovRange.start <= 4 * 1_024 * 1_024,
              let moov = try? read(handle, at: moovRange.start, count: Int(moovRange.end - moovRange.start)),
              let trak = moov.box("trak"),
              let mdia = moov.box("mdia", within: trak),
              let mdhd = moov.box("mdhd", within: mdia) else { return nil }
        let timescale = moov.byte(at: mdhd.start) == 1
            ? moov.uint32(at: mdhd.start + 20)
            : moov.uint32(at: mdhd.start + 12)
        guard timescale > 0 else { return nil }

        // A fragmented file ends with its last fragment, and its `mvhd` can claim the wrong length.
        if let lastMoofRange,
           lastMoofRange.end > lastMoofRange.start,
           lastMoofRange.end - lastMoofRange.start <= 4 * 1_024 * 1_024,
           let moof = try? read(handle, at: lastMoofRange.start, count: Int(lastMoofRange.end - lastMoofRange.start)),
           let end = fragmentEnd(in: moof, timescale: timescale) {
            return end
        }

        // A plain file reports its length in `mvhd`.
        if let mvhd = moov.box("mvhd") {
            let duration = moov.byte(at: mvhd.start) == 1
                ? moov.uint64(at: mvhd.start + 24)
                : UInt64(moov.uint32(at: mvhd.start + 16))
            if duration > 0 { return Double(duration) / Double(timescale) }
        }
        return nil
    }

    private static func fragmentEnd(in moof: Data, timescale: UInt32) -> Double? {
        guard let traf = moof.box("traf"),
              let tfdt = moof.box("tfdt", within: traf) else { return nil }
        var decodeTime = moof.byte(at: tfdt.start) == 1
            ? moof.uint64(at: tfdt.start + 4)
            : UInt64(moof.uint32(at: tfdt.start + 4))

        // `tfhd` can supply the duration its `trun` samples leave out.
        var defaultDuration: UInt32 = 0
        if let tfhd = moof.box("tfhd", within: traf) {
            let flags = moof.uint32(at: tfhd.start) & 0xFF_FFFF
            var cursor = tfhd.start + 8
            if flags & 0x01 != 0 { cursor += 8 }
            if flags & 0x02 != 0 { cursor += 4 }
            if flags & 0x08 != 0 { defaultDuration = moof.uint32(at: cursor) }
        }

        var found = false
        var cursor = traf.start
        while cursor < traf.end {
            guard let next = moof.box(at: cursor, within: traf) else { break }
            cursor = next.end
            guard next.type == "trun" else { continue }
            let flags = moof.uint32(at: next.start) & 0xFF_FFFF
            let count = moof.uint32(at: next.start + 4)
            var sample = next.start + 8
            if flags & 0x01 != 0 { sample += 4 }
            if flags & 0x04 != 0 { sample += 4 }
            let hasDuration = flags & 0x100 != 0
            let hasSize = flags & 0x200 != 0
            let hasFlags = flags & 0x400 != 0
            let hasOffset = flags & 0x800 != 0
            for _ in 0..<count {
                let duration = hasDuration ? moof.uint32(at: sample) : defaultDuration
                if hasDuration { sample += 4 }
                if hasSize { sample += 4 }
                if hasFlags { sample += 4 }
                if hasOffset { sample += 4 }
                guard sample <= next.end else { return nil }
                decodeTime += UInt64(duration)
                found = true
            }
        }
        guard found else { return nil }
        return Double(decodeTime) / Double(timescale)
    }

    private static func read(_ handle: FileHandle, at offset: Int64, count: Int) throws -> Data? {
        try handle.seek(toOffset: UInt64(max(0, offset)))
        return try handle.read(upToCount: count)
    }
}

private extension Data {
    /// Where a box's content sits inside the data it was read from.
    struct BoxRange {
        let type: String
        let start: Int
        let end: Int
    }

    func uint32(at index: Int) -> UInt32 {
        guard index >= 0, index + 4 <= count else { return 0 }
        return self[index..<index + 4].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    func uint64(at index: Int) -> UInt64 {
        guard index >= 0, index + 8 <= count else { return 0 }
        return self[index..<index + 8].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    func byte(at index: Int) -> UInt8 {
        index >= 0 && index < count ? self[index] : 0
    }

    func string(at index: Int, length: Int) -> String {
        guard index >= 0, index + length <= count else { return "" }
        return String(decoding: self[index..<index + length], as: UTF8.self)
    }

    /// The first box of `type`, inside `range` when one is given.
    func box(_ type: String, within range: BoxRange? = nil) -> BoxRange? {
        var cursor = range?.start ?? 0
        let limit = range?.end ?? count
        while cursor + 8 <= limit {
            let size = Int(uint32(at: cursor))
            guard size >= 8, cursor + size <= limit else { return nil }
            if string(at: cursor + 4, length: 4) == type {
                return BoxRange(type: type, start: cursor + 8, end: cursor + size)
            }
            cursor += size
        }
        return nil
    }

    /// The box starting at `offset`, whichever type it is.
    func box(at offset: Int, within range: BoxRange) -> BoxRange? {
        guard offset + 8 <= range.end else { return nil }
        let size = Int(uint32(at: offset))
        guard size >= 8, offset + size <= range.end else { return nil }
        return BoxRange(type: string(at: offset + 4, length: 4), start: offset + 8, end: offset + size)
    }
}
