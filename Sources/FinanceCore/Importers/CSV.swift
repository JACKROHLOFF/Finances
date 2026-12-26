import Foundation

public enum CSV {
    /// RFC 4180-ish: quoted fields, escaped quotes, CRLF, BOM.
    public static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text.unicodeScalars)
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.unicodeScalars.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.unicodeScalars.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == "," {
                row.append(field)
                field = ""
            } else if c == "\n" || c == "\r" {
                if c == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.unicodeScalars.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    /// "- $1,234.56", "+ $10.00", "$5", "(5.00)", "-25.00" → Decimal. Exact, no floating point.
    public static func money(_ raw: String?) -> Decimal? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        var negative = false
        if s.hasPrefix("("), s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        s = s.filter { !$0.isWhitespace }
        if s.hasPrefix("-") {
            negative.toggle()
            s.removeFirst()
        } else if s.hasPrefix("+") {
            s.removeFirst()
        }
        s = s.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        if s.count >= 3, s.prefix(3).allSatisfy({ $0.isUppercase && $0.isLetter }) { s = String(s.dropFirst(3)) }
        guard !s.isEmpty, s.allSatisfy({ $0.isNumber || $0 == "." }), s.filter({ $0 == "." }).count <= 1,
              let d = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        return negative ? -d : d
    }

    /// MM/DD/YYYY, M/D/YY or YYYY-MM-DD(…) → yyyy-MM-dd.
    public static func day(_ raw: String) -> Day? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.count >= 10 {
            let p = Array(s.prefix(10))
            if p[4] == "-", p[7] == "-", p.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || $0.element.isNumber }) {
                return String(p)
            }
        }
        let parts = s.split(separator: "/")
        guard parts.count == 3, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        let m = parts[0], d = parts[1]
        var y = String(parts[2])
        if y.count == 2 { y = "20" + y }
        guard y.count == 4, (1...2).contains(m.count), (1...2).contains(d.count) else { return nil }
        return "\(y)-\(m.count == 1 ? "0" : "")\(m)-\(d.count == 1 ? "0" : "")\(d)"
    }

    /// Case-insensitive header lookup.
    public struct Header {
        let map: [String: Int]
        public init(_ row: [String]) {
            var m: [String: Int] = [:]
            for (i, h) in row.enumerated() { m[h.trimmingCharacters(in: .whitespaces).lowercased()] = m[h.trimmingCharacters(in: .whitespaces).lowercased()] ?? i }
            map = m
        }
        public subscript(_ name: String) -> Int? { map[name.lowercased()] }
    }
}

extension Array where Element == String {
    subscript(safe index: Int?) -> String? {
        guard let index, index >= 0, index < count else { return nil }
        return self[index].trimmingCharacters(in: .whitespaces)
    }
}
