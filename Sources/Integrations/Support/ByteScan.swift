import Darwin
import Foundation

/// Byte-level helpers for picking a few fields out of long JSON lines without parsing the
/// whole line. One Claude Code transcript line can hold an entire file's contents, so finding
/// the handful of fields we need with `memmem` is far cheaper than a full JSON parse.
/// All positions are indexes into the buffer; `to` is exclusive.
enum ByteScan {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    static func find(_ needle: [UInt8], in hay: Bytes, from: Int, to: Int) -> Int? {
        let n = needle.count
        guard n > 0, from >= 0, to <= hay.count, to - from >= n, let base = hay.baseAddress else { return nil }
        return needle.withUnsafeBufferPointer { nb -> Int? in
            guard let hit = memmem(base + from, to - from, nb.baseAddress!, n) else { return nil }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
        }
    }

    static func contains(_ needle: [UInt8], in hay: Bytes, from: Int, to: Int) -> Bool {
        find(needle, in: hay, from: from, to: to) != nil
    }

    static func last(_ needle: [UInt8], in hay: Bytes, from: Int, to: Int) -> Int? {
        var found: Int?
        var start = from
        while let i = find(needle, in: hay, from: start, to: to) {
            found = i
            start = i + 1
        }
        return found
    }

    /// Index of the closing quote of a JSON string whose contents start at `start`.
    static func stringEnd(in hay: Bytes, from start: Int, to end: Int) -> Int? {
        var i = start
        while i < end {
            switch hay[i] {
            case 0x5C: i += 2       // backslash: skip the escaped character
            case 0x22: return i     // closing quote
            default: i += 1
            }
        }
        return nil
    }

    /// Range of the raw (still escaped) string value after `pattern`, which ends with the
    /// opening quote, e.g. `"model":"`.
    static func stringRange(after pattern: [UInt8], in hay: Bytes, from: Int, to: Int,
                            last useLast: Bool = false) -> Range<Int>? {
        let hit = useLast ? last(pattern, in: hay, from: from, to: to) : find(pattern, in: hay, from: from, to: to)
        guard let k = hit else { return nil }
        let start = k + pattern.count
        guard let end = stringEnd(in: hay, from: start, to: to) else { return nil }
        return start..<end
    }

    /// The string value after `pattern` with JSON escapes decoded, at most `maxBytes` long.
    static func string(after pattern: [UInt8], in hay: Bytes, from: Int, to: Int,
                       last useLast: Bool = false, maxBytes: Int = 512) -> String? {
        guard let r = stringRange(after: pattern, in: hay, from: from, to: to, last: useLast) else { return nil }
        let end = Swift.min(r.upperBound, r.lowerBound + maxBytes)
        return unescape(Bytes(rebasing: hay[r.lowerBound..<end]))
    }

    /// End (exclusive) of the JSON object that starts at `start`, or nil if `start` isn't `{`.
    static func objectEnd(in hay: Bytes, from start: Int, to end: Int) -> Int? {
        guard start < end, hay[start] == 0x7B else { return nil }
        var depth = 0
        var i = start
        while i < end {
            switch hay[i] {
            case 0x22:
                guard let e = stringEnd(in: hay, from: i + 1, to: end) else { return nil }
                i = e + 1
                continue
            case 0x7B:
                depth += 1
            case 0x7D:
                depth -= 1
                if depth == 0 { return i + 1 }
            default:
                break
            }
            i += 1
        }
        return nil
    }

    /// The (small) JSON object right after `pattern`, which ends with `:`, parsed.
    static func object(after pattern: [UInt8], in hay: Bytes, from: Int, to: Int,
                       last useLast: Bool = false) -> [String: Any]? {
        let hit = useLast ? last(pattern, in: hay, from: from, to: to) : find(pattern, in: hay, from: from, to: to)
        guard let k = hit else { return nil }
        let start = k + pattern.count
        guard let end = objectEnd(in: hay, from: start, to: to) else { return nil }
        let data = Data(Bytes(rebasing: hay[start..<end]))
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Decodes JSON string escapes. Stops quietly at a cut-off escape, so it is safe on a
    /// truncated value.
    static func unescape(_ raw: Bytes) -> String {
        var out = [UInt8]()
        out.reserveCapacity(raw.count)
        let n = raw.count
        var i = 0
        func hex4(_ at: Int) -> UInt32? {
            guard at + 4 <= n else { return nil }
            var v: UInt32 = 0
            for k in 0..<4 {
                let c = raw[at + k]
                let d: UInt32
                switch c {
                case 0x30...0x39: d = UInt32(c - 0x30)
                case 0x41...0x46: d = UInt32(c - 0x41 + 10)
                case 0x61...0x66: d = UInt32(c - 0x61 + 10)
                default: return nil
                }
                v = v << 4 | d
            }
            return v
        }
        while i < n {
            let c = raw[i]
            guard c == 0x5C else { out.append(c); i += 1; continue }
            guard i + 1 < n else { break }
            let e = raw[i + 1]
            i += 2
            switch e {
            case 0x6E: out.append(0x0A)          // \n
            case 0x74: out.append(0x09)          // \t
            case 0x72: out.append(0x0D)          // \r
            case 0x62, 0x66: out.append(0x20)    // \b \f
            case 0x75:                           // \uXXXX
                guard var v = hex4(i) else { i = n; break }
                i += 4
                if (0xD800...0xDBFF).contains(v), i + 6 <= n, raw[i] == 0x5C, raw[i + 1] == 0x75,
                   let lo = hex4(i + 2), (0xDC00...0xDFFF).contains(lo) {
                    v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00)
                    i += 6
                }
                if let scalar = Unicode.Scalar(v) {
                    Unicode.UTF8.encode(scalar) { out.append($0) }
                }
            default: out.append(e)               // \" \\ \/
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Fast timestamp helpers for transcript lines (ISO 8601 parsing is a hot path there).
enum Clock {
    /// Seconds since 1970 for `YYYY-MM-DDTHH:MM:SS[.fff](Z|±HH:MM)` in `p[s..<e]`.
    static func epoch(iso p: ByteScan.Bytes, _ s: Int, _ e: Int) -> TimeInterval? {
        let len = e - s
        guard len >= 19 else { return nil }
        func digits(_ off: Int, _ count: Int) -> Int? {
            var v = 0
            for k in 0..<count {
                let c = p[s + off + k]
                guard c >= 0x30, c <= 0x39 else { return nil }
                v = v * 10 + Int(c - 0x30)
            }
            return v
        }
        guard let y = digits(0, 4), let mo = digits(5, 2), let d = digits(8, 2),
              let h = digits(11, 2), let mi = digits(14, 2), let sec = digits(17, 2),
              (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var i = 19
        var frac = 0.0
        if i < len, p[s + i] == 0x2E {
            var scale = 0.1
            i += 1
            while i < len, p[s + i] >= 0x30, p[s + i] <= 0x39 {
                frac += Double(p[s + i] - 0x30) * scale
                scale /= 10
                i += 1
            }
        }
        var offset = 0
        if i + 6 <= len, p[s + i] == 0x2B || p[s + i] == 0x2D,
           let oh = digits(i + 1, 2), let om = digits(i + 4, 2) {
            offset = (oh * 3600 + om * 60) * (p[s + i] == 0x2D ? -1 : 1)
        }
        let days = daysFromCivil(y, mo, d)
        return TimeInterval(days * 86400 + h * 3600 + mi * 60 + sec - offset) + frac
    }

    static func epoch(iso string: String) -> TimeInterval? {
        let utf8 = Array(string.utf8)
        return utf8.withUnsafeBufferPointer { epoch(iso: $0, 0, $0.count) }
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// The local calendar day of `t` as YYYYMMDD.
    static func localDayKey(_ t: TimeInterval) -> Int {
        var tt = time_t(t)
        var parts = tm()
        localtime_r(&tt, &parts)
        return Int(parts.tm_year + 1900) * 10_000 + Int(parts.tm_mon + 1) * 100 + Int(parts.tm_mday)
    }
}
