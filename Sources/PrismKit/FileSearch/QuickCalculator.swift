// SPDX-License-Identifier: MIT

import Darwin
import Security
import SwiftUI

/// 文件搜索框内联计算器与换算结果。
struct QuickCalcResult: Equatable, Hashable {
    let title: String
    let copyValue: String
    let subtitle: String
    let symbol: String
    var colorPreview: ClipboardColorInfo? = nil
}

/// 纯本地、零联网的快捷计算器与常用换算器（四则/括号/幂/百分比、进制、Unix 时间戳、单位换算、颜色、日期、时区、生成器与人民币大写）。
enum QuickCalculator {
    static func evaluate(_ rawQuery: String, now: Date = Date(), timeZone: TimeZone = .current) -> QuickCalcResult? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 120 else { return nil }

        if let color = evaluateColor(query) {
            return color
        }
        if let currency = evaluateChineseCurrency(query) {
            return currency
        }
        if let utility = evaluateGeneratorsAndEncoders(query) {
            return utility
        }
        if let tz = evaluateTimezone(query, now: now, timeZone: timeZone) {
            return tz
        }
        if let dateMath = evaluateDateMath(query, now: now, timeZone: timeZone) {
            return dateMath
        }
        if let ts = evaluateTimestamp(query, now: now, timeZone: timeZone) {
            return ts
        }
        if let radix = evaluateRadix(query) {
            return radix
        }
        if let unit = evaluateUnitConversion(query) {
            return unit
        }
        if let math = evaluateMath(query) {
            return math
        }
        return nil
    }

    private static let inputKeywordsTimestamp: Set<String> = ["now", "timestamp", "ts", "时间戳"]
    private static let inputKeywordsHex: Set<String> = ["hex", "16", "十六进制"]
    private static let inputKeywordsBin: Set<String> = ["bin", "2", "二进制"]
    private static let inputKeywordsOct: Set<String> = ["oct", "8", "八进制"]
    private static let inputKeywordsDec: Set<String> = ["dec", "10", "十进制"]
    private static let inputKeywordsSeparators: [String] = [" to ", " in ", " -> ", "->", " 转 ", "转"]
    private static let inputKeywordsToday: Set<String> = ["today", "今天"]
    private static let inputKeywordsWeek: Set<String> = ["week", "第几周", "周数"]
    private static let inputKeywordsNowKeywords: Set<String> = ["now", "现在"]
    private static let inputKeywordsDateNowTokens: Set<String> = ["today", "今天", "now"]
    private static let inputKeywordsDateDayUnits: Set<String> = ["d", "day", "days", "天"]
    private static let inputKeywordsDateWeekUnits: Set<String> = ["w", "week", "weeks", "周"]
    private static let inputKeywordsDateMonthUnits: Set<String> = ["m", "month", "months", "月", "个月"]
    private static let inputKeywordsDateYearUnits: Set<String> = ["y", "year", "years", "年"]
    private static let inputKeywordsCurrencyPrefixes: [String] = ["大写", "人民币", "rmb", "cny", "¥", "￥"]
    private static let inputKeywordsCurrencySuffixes: [String] = ["转中文大写", "转大写", "中文大写", "大写", "人民币", "rmb", "cny"]
    private static let inputKeywordsCurrencyTargets: Set<String> = ["大写", "中文大写", "人民币"]
    private static let inputKeywordsCurrencyDigits: [String] = ["零", "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖"]
    private static let inputKeywordsCurrencyPlaceUnits: [String] = ["仟", "佰", "拾", ""]
    private static let inputKeywordsCurrencySectionUnits: [String] = ["", "万", "亿", "万亿"]
    private static let inputKeywordsCurrencyYuan = "元"
    private static let inputKeywordsCurrencyJiao = "角"
    private static let inputKeywordsCurrencyFen = "分"
    private static let inputKeywordsCurrencyZheng = "整"
    private static let inputKeywordsTimezoneChinaAliases: Set<String> = ["cst", "beijing", "shanghai", "bj", "北京", "上海"]
    private static let inputKeywordsTimezoneTokyoAliases: Set<String> = ["jst", "tokyo", "东京"]
    private static let inputKeywordsTimezoneNYAliases: Set<String> = ["ny", "nyc", "纽约"]
    private static let inputKeywordsTimezoneBerlinAliases: Set<String> = ["berlin", "柏林"]
    private static let inputKeywordsTimezoneLondonAliases: Set<String> = ["london", "伦敦"]
    private static let inputKeywordsTimezoneSingaporeAliases: Set<String> = ["sgt", "singapore", "新加坡"]

    // MARK: - 颜色预览与格式转换

    private static func evaluateColor(_ query: String) -> QuickCalcResult? {
        let lower = query.lowercased()
        if let (lhs, rhs) = splitConversion(lower), let color = ClipboardColorInfo.parse(lhs) {
            let target: String?
            switch rhs {
            case "hex": target = color.hexString
            case "rgb", "rgba": target = color.rgbString
            case "hsl", "hsla": target = color.hslString
            case "argb": target = color.argbHexString
            default: target = nil
            }
            if let target {
                let second = target == color.hexString ? color.rgbString : color.hexString
                let third = target == color.hslString ? color.rgbString : color.hslString
                return QuickCalcResult(
                    title: target,
                    copyValue: target,
                    subtitle: L("%@ · %@ · Enter 复制", second, third),
                    symbol: "paintpalette.fill",
                    colorPreview: color
                )
            }
        }

        guard let color = ClipboardColorInfo.parse(query) else { return nil }
        let startsWithHex = query.hasPrefix("#")
        let primary = startsWithHex ? color.rgbString : color.hexString
        let secondary = startsWithHex ? color.hexString : color.rgbString
        return QuickCalcResult(
            title: primary,
            copyValue: primary,
            subtitle: L("%@ · %@ · Enter 复制", secondary, color.hslString),
            symbol: "paintpalette.fill",
            colorPreview: color
        )
    }

    // MARK: - 人民币财务大写

    private static func evaluateChineseCurrency(_ query: String) -> QuickCalcResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        var numericSlice: String?

        if let (lhs, rhs) = splitConversion(lower), inputKeywordsCurrencyTargets.contains(rhs) {
            numericSlice = lhs
        } else {
            for prefix in inputKeywordsCurrencyPrefixes where lower.hasPrefix(prefix) {
                let candidate = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty {
                    numericSlice = candidate
                    break
                }
            }
            if numericSlice == nil {
                for suffix in inputKeywordsCurrencySuffixes where lower.hasSuffix(suffix) {
                    let candidate = String(lower.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty {
                        numericSlice = candidate
                        break
                    }
                }
            }
        }

        guard let rawAmount = numericSlice, let totalFen = parseCurrencyAmountInFen(rawAmount) else { return nil }
        let formatted = formatChineseCurrency(totalFen: totalFen)
        return QuickCalcResult(
            title: formatted,
            copyValue: formatted,
            subtitle: L("人民币大写 · Enter 复制"),
            symbol: "yensign.circle.fill"
        )
    }

    static func parseCurrencyAmountInFen(_ raw: String) -> Int64? {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }

        let parts = cleaned.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let intSub = String(parts[0])
        let fracSub = parts.count == 2 ? String(parts[1]) : ""

        guard !intSub.isEmpty,
              intSub.allSatisfy({ $0.isASCII && $0.isNumber }),
              fracSub.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }

        let strippedInt = String(intSub.drop(while: { $0 == "0" }))
        let normalizedInt = strippedInt.isEmpty ? "0" : strippedInt
        // 最多支持 15 位整数（999 万亿），避免 Int64 溢出
        guard normalizedInt.count <= 15, let yuan = Int64(normalizedInt) else { return nil }

        let fracChars = Array(fracSub)
        let jiao = fracChars.count >= 1 ? Int(String(fracChars[0])) ?? 0 : 0
        let fen = fracChars.count >= 2 ? Int(String(fracChars[1])) ?? 0 : 0
        let third = fracChars.count >= 3 ? Int(String(fracChars[2])) ?? 0 : 0

        var totalFen = yuan * 100 + Int64(jiao * 10 + fen)
        if third >= 5 { totalFen += 1 }
        return totalFen
    }

    static func formatChineseCurrency(totalFen: Int64) -> String {
        if totalFen == 0 {
            return inputKeywordsCurrencyDigits[0] + inputKeywordsCurrencyYuan + inputKeywordsCurrencyZheng
        }
        let yuan = totalFen / 100
        let jiao = Int((totalFen / 10) % 10)
        let fen = Int(totalFen % 10)
        var out = ""

        if yuan > 0 {
            var remaining = yuan
            var sections: [Int] = []
            while remaining > 0 {
                sections.append(Int(remaining % 10_000))
                remaining /= 10_000
            }

            var hasOutput = false
            var needZero = false
            for idx in stride(from: sections.count - 1, through: 0, by: -1) {
                let section = sections[idx]
                if section == 0 {
                    if hasOutput { needZero = true }
                } else {
                    if hasOutput && (needZero || section < 1000) {
                        out += inputKeywordsCurrencyDigits[0]
                    }
                    out += formatFourDigits(section) + inputKeywordsCurrencySectionUnits[idx]
                    hasOutput = true
                    needZero = false
                }
            }
            out += inputKeywordsCurrencyYuan
        }

        if jiao == 0 && fen == 0 {
            out += inputKeywordsCurrencyZheng
        } else if jiao == 0 && fen > 0 {
            if yuan > 0 {
                out += inputKeywordsCurrencyDigits[0]
            }
            out += inputKeywordsCurrencyDigits[fen] + inputKeywordsCurrencyFen
        } else {
            out += inputKeywordsCurrencyDigits[jiao] + inputKeywordsCurrencyJiao
            if fen > 0 {
                out += inputKeywordsCurrencyDigits[fen] + inputKeywordsCurrencyFen
            }
        }
        return out
    }

    private static func formatFourDigits(_ section: Int) -> String {
        let digits = [
            section / 1000,
            (section / 100) % 10,
            (section / 10) % 10,
            section % 10,
        ]
        var out = ""
        var started = false
        var pendingZero = false
        for (i, digit) in digits.enumerated() {
            if digit == 0 {
                if started { pendingZero = true }
            } else {
                if pendingZero {
                    out += inputKeywordsCurrencyDigits[0]
                    pendingZero = false
                }
                out += inputKeywordsCurrencyDigits[digit] + inputKeywordsCurrencyPlaceUnits[i]
                started = true
            }
        }
        return out
    }

    // MARK: - 快捷生成器与内联编解码

    private static func evaluateGeneratorsAndEncoders(_ query: String) -> QuickCalcResult? {
        let lower = query.lowercased()

        if lower == "uuid" {
            let value = UUID().uuidString.lowercased()
            return QuickCalcResult(
                title: value,
                copyValue: value,
                subtitle: L("随机 UUID · Enter 复制"),
                symbol: "number.circle.fill"
            )
        }

        if lower == "ip" || lower == "myip" {
            let addresses = localIPv4Addresses()
            guard let primary = addresses.first else { return nil }
            let extra = addresses.dropFirst().map(\.address).joined(separator: ", ")
            let subtitle = extra.isEmpty
                ? L("本机局域网 IP（%@）· Enter 复制", primary.interface)
                : L("本机局域网 IP（%@）· 其他：%@ · Enter 复制", primary.interface, extra)
            return QuickCalcResult(
                title: primary.address,
                copyValue: primary.address,
                subtitle: subtitle,
                symbol: "network"
            )
        }

        // pwd / pwd 16 / pwd 24
        let parts = lower.split(whereSeparator: \.isWhitespace).map(String.init)
        if let head = parts.first, head == "pwd" || head == "password", parts.count <= 2 {
            let requested: Int
            if parts.count == 2 {
                guard parts[1].allSatisfy({ $0.isASCII && $0.isNumber }), let parsed = Int(parts[1]) else {
                    return nil
                }
                requested = parsed
            } else {
                requested = 16
            }
            let length = min(max(requested, 8), 64)
            let password = generateSecurePassword(length: length)
            return QuickCalcResult(
                title: password,
                copyValue: password,
                subtitle: L("随机密码（%ld 位）· Enter 复制", length),
                symbol: "key.fill"
            )
        }

        // b64 <text> / unb64 <b64>
        if lower.hasPrefix("b64 ") {
            let payload = String(query.dropFirst(4))
            guard !payload.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let encoded = Data(payload.utf8).base64EncodedString()
            return QuickCalcResult(
                title: encoded,
                copyValue: encoded,
                subtitle: L("Base64 编码 · Enter 复制"),
                symbol: "chevron.left.forwardslash.chevron.right"
            )
        }
        if lower.hasPrefix("unb64 ") {
            let raw = String(query.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, let decoded = decodeBase64(raw) else { return nil }
            return QuickCalcResult(
                title: decoded,
                copyValue: decoded,
                subtitle: L("Base64 解码 · Enter 复制"),
                symbol: "chevron.left.forwardslash.chevron.right"
            )
        }

        // url <text> / unurl <encoded>
        if lower.hasPrefix("url ") {
            let payload = String(query.dropFirst(4))
            guard !payload.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            guard let encoded = payload.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return QuickCalcResult(
                title: encoded,
                copyValue: encoded,
                subtitle: L("URL 编码 · Enter 复制"),
                symbol: "link.circle.fill"
            )
        }
        if lower.hasPrefix("unurl ") {
            let payload = String(query.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payload.isEmpty, let decoded = payload.removingPercentEncoding else { return nil }
            return QuickCalcResult(
                title: decoded,
                copyValue: decoded,
                subtitle: L("URL 解码 · Enter 复制"),
                symbol: "link.circle.fill"
            )
        }

        return nil
    }

    private static func decodeBase64(_ input: String) -> String? {
        var normalized = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: normalized),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return text
    }

    static func generateSecurePassword(length: Int) -> String {
        let clamped = min(max(length, 8), 64)
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        let symbols = Array("!@#$%^&*-_=+")
        let all = upper + lower + digits + symbols

        var chars: [Character] = [
            upper[secureRandomIndex(upperBound: upper.count)],
            lower[secureRandomIndex(upperBound: lower.count)],
            digits[secureRandomIndex(upperBound: digits.count)],
            symbols[secureRandomIndex(upperBound: symbols.count)],
        ]
        while chars.count < clamped {
            chars.append(all[secureRandomIndex(upperBound: all.count)])
        }
        for i in stride(from: chars.count - 1, through: 1, by: -1) {
            let j = secureRandomIndex(upperBound: i + 1)
            chars.swapAt(i, j)
        }
        return String(chars)
    }

    private static func secureRandomIndex(upperBound: Int) -> Int {
        precondition(upperBound > 0 && upperBound <= 256)
        let limit = 256 - (256 % upperBound)
        var byte: UInt8 = 0
        while true {
            let status = SecRandomCopyBytes(kSecRandomDefault, 1, &byte)
            if status != errSecSuccess {
                return Int.random(in: 0..<upperBound)
            }
            if Int(byte) < limit {
                return Int(byte) % upperBound
            }
        }
    }

    static func localIPv4Addresses() -> [(interface: String, address: String)] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var found: [(interface: String, address: String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = pointer {
            let flags = UInt32(current.pointee.ifa_flags)
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            if isUp && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buffer)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.hasPrefix("169.254.") {
                        found.append((name, ip))
                    }
                }
            }
            pointer = current.pointee.ifa_next
        }

        return found.sorted { lhs, rhs in
            interfaceRank(lhs.interface) < interfaceRank(rhs.interface)
        }
    }

    private static func interfaceRank(_ name: String) -> (Int, String) {
        if name == "en0" { return (0, name) }
        if name.hasPrefix("en") { return (1, name) }
        if name.hasPrefix("bridge") || name.hasPrefix("utun") { return (3, name) }
        return (2, name)
    }

    // MARK: - 时区换算

    private static func evaluateTimezone(_ query: String, now: Date, timeZone: TimeZone) -> QuickCalcResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard let (lhs, rhs) = splitConversion(lower),
              let target = resolveTimeZone(rhs)
        else { return nil }

        let sourceDate: Date
        let sourceTZ: TimeZone
        let sourceLabel: String
        let isNowQuery: Bool

        if inputKeywordsNowKeywords.contains(lhs) {
            sourceDate = now
            sourceTZ = timeZone
            sourceLabel = timeZone.abbreviation(for: now) ?? "Local"
            isNowQuery = true
        } else {
            guard let parsed = parseTimeAndOptionalZone(lhs, now: now, defaultZone: timeZone) else {
                return nil
            }
            sourceDate = parsed.date
            sourceTZ = parsed.zone
            sourceLabel = parsed.label
            isNowQuery = false
        }

        let sourceHHmm = formatTimeOnly(sourceDate, timeZone: sourceTZ)
        let targetHHmm = formatTimeOnly(sourceDate, timeZone: target.zone)
        let targetFull = formatDateTimeShort(sourceDate, timeZone: target.zone)
        let dayDelta = calendarDayDelta(date: sourceDate, from: sourceTZ, to: target.zone)

        let title: String
        let copyValue: String
        if isNowQuery {
            title = "\(targetFull) \(target.label)"
            copyValue = targetFull
        } else {
            copyValue = targetHHmm
            switch dayDelta {
            case 0:
                title = "\(targetHHmm) \(target.label)"
            case 1:
                title = L("%@ %@（次日）", targetHHmm, target.label)
            case -1:
                title = L("%@ %@（前一天）", targetHHmm, target.label)
            default:
                title = "\(targetFull) \(target.label)"
            }
        }

        return QuickCalcResult(
            title: title,
            copyValue: copyValue,
            subtitle: L("%@ %@ → %@ %@ · Enter 复制", sourceHHmm, sourceLabel, targetFull, target.label),
            symbol: "globe"
        )
    }

    private static func resolveTimeZone(_ raw: String) -> (zone: TimeZone, label: String)? {
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if key == "utc" { return (TimeZone(secondsFromGMT: 0)!, "UTC") }
        if key == "gmt" { return (TimeZone(secondsFromGMT: 0)!, "GMT") }
        if inputKeywordsTimezoneChinaAliases.contains(key), let tz = TimeZone(identifier: "Asia/Shanghai") {
            return (tz, "CST")
        }
        if inputKeywordsTimezoneTokyoAliases.contains(key), let tz = TimeZone(identifier: "Asia/Tokyo") {
            return (tz, "JST")
        }
        if key == "pst" { return (TimeZone(secondsFromGMT: -8 * 3600)!, "PST") }
        if key == "pdt" { return (TimeZone(secondsFromGMT: -7 * 3600)!, "PDT") }
        if key == "sf" || key == "la" || key == "pt", let tz = TimeZone(identifier: "America/Los_Angeles") {
            return (tz, "PT")
        }
        if key == "est" { return (TimeZone(secondsFromGMT: -5 * 3600)!, "EST") }
        if key == "edt" { return (TimeZone(secondsFromGMT: -4 * 3600)!, "EDT") }
        if inputKeywordsTimezoneNYAliases.contains(key) || key == "et", let tz = TimeZone(identifier: "America/New_York") {
            return (tz, "ET")
        }
        if key == "cet" { return (TimeZone(secondsFromGMT: 1 * 3600)!, "CET") }
        if key == "cest" { return (TimeZone(secondsFromGMT: 2 * 3600)!, "CEST") }
        if inputKeywordsTimezoneBerlinAliases.contains(key), let tz = TimeZone(identifier: "Europe/Berlin") {
            return (tz, "Berlin")
        }
        if key == "bst" { return (TimeZone(secondsFromGMT: 1 * 3600)!, "BST") }
        if inputKeywordsTimezoneLondonAliases.contains(key), let tz = TimeZone(identifier: "Europe/London") {
            return (tz, "London")
        }
        if key == "ist", let tz = TimeZone(identifier: "Asia/Kolkata") {
            return (tz, "IST")
        }
        if inputKeywordsTimezoneSingaporeAliases.contains(key), let tz = TimeZone(identifier: "Asia/Singapore") {
            return (tz, "SGT")
        }
        return nil
    }

    private static func parseTimeAndOptionalZone(
        _ lhs: String,
        now: Date,
        defaultZone: TimeZone
    ) -> (date: Date, zone: TimeZone, label: String)? {
        let tokens = lhs.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty, tokens.count <= 3 else { return nil }

        var timeToken = tokens[0]
        var nextIndex = 1
        var ampmSuffix: String?

        if timeToken.hasSuffix("am") || timeToken.hasSuffix("pm") {
            ampmSuffix = String(timeToken.suffix(2))
            timeToken = String(timeToken.dropLast(2))
        } else if nextIndex < tokens.count, tokens[nextIndex] == "am" || tokens[nextIndex] == "pm" {
            ampmSuffix = tokens[nextIndex]
            nextIndex += 1
        }

        let hasColon = timeToken.contains(":")
        guard hasColon || ampmSuffix != nil else { return nil }

        let hour: Int
        let minute: Int
        let second: Int
        if hasColon {
            let parts = timeToken.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3,
                  parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let h = Int(parts[0]), let m = Int(parts[1])
            else { return nil }
            let s = parts.count == 3 ? (Int(parts[2]) ?? -1) : 0
            guard (0...23).contains(h), (0...59).contains(m), (0...59).contains(s) else { return nil }
            hour = h
            minute = m
            second = s
        } else {
            guard !timeToken.isEmpty,
                  timeToken.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let h = Int(timeToken), (1...12).contains(h)
            else { return nil }
            hour = h
            minute = 0
            second = 0
        }

        var adjustedHour = hour
        if let ampm = ampmSuffix {
            guard (1...12).contains(hour) else { return nil }
            if ampm == "am" {
                adjustedHour = hour == 12 ? 0 : hour
            } else {
                adjustedHour = hour == 12 ? 12 : hour + 12
            }
        }

        let sourceZone: TimeZone
        let sourceLabel: String
        if nextIndex < tokens.count {
            let zoneQuery = tokens[nextIndex...].joined(separator: " ")
            guard let resolved = resolveTimeZone(zoneQuery) else { return nil }
            sourceZone = resolved.zone
            sourceLabel = resolved.label
        } else {
            sourceZone = defaultZone
            sourceLabel = defaultZone.abbreviation(for: now) ?? "Local"
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = sourceZone
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = adjustedHour
        comps.minute = minute
        comps.second = second
        guard let date = cal.date(from: comps) else { return nil }
        return (date, sourceZone, sourceLabel)
    }

    private static func calendarDayDelta(date: Date, from sourceTZ: TimeZone, to targetTZ: TimeZone) -> Int {
        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = sourceTZ
        var dstCal = Calendar(identifier: .gregorian)
        dstCal.timeZone = targetTZ
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        let srcComps = srcCal.dateComponents([.year, .month, .day], from: date)
        let dstComps = dstCal.dateComponents([.year, .month, .day], from: date)
        guard let srcDay = utcCal.date(from: srcComps),
              let dstDay = utcCal.date(from: dstComps)
        else { return 0 }
        return utcCal.dateComponents([.day], from: srcDay, to: dstDay).day ?? 0
    }

    private static func formatTimeOnly(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private static func formatDateTimeShort(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    // MARK: - 日期计算与周数

    private static func evaluateDateMath(_ query: String, now: Date, timeZone: TimeZone) -> QuickCalcResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        if inputKeywordsToday.contains(lower) {
            let todayStart = cal.startOfDay(for: now)
            let dateStr = formatDateOnly(todayStart, timeZone: timeZone)
            let weekday = formatWeekday(todayStart, timeZone: timeZone)
            let week = isoWeekInfo(todayStart, timeZone: timeZone).week
            return QuickCalcResult(
                title: dateStr,
                copyValue: dateStr,
                subtitle: L("%@ · 第 %ld 周 · Enter 复制", weekday, week),
                symbol: "calendar"
            )
        }

        if inputKeywordsWeek.contains(lower) {
            let todayStart = cal.startOfDay(for: now)
            let info = isoWeekInfo(todayStart, timeZone: timeZone)
            let weekday = formatWeekday(todayStart, timeZone: timeZone)
            return QuickCalcResult(
                title: L("第 %ld 周 · %@", info.week, weekday),
                copyValue: "\(info.week)",
                subtitle: L("%ld 年 · %@ ~ %@ · Enter 复制", info.year, info.startStr, info.endStr),
                symbol: "calendar"
            )
        }

        guard let (lhsDate, restAfterLHS) = parseLeadingDateToken(lower, now: now, calendar: cal) else {
            return nil
        }
        let rest = restAfterLHS.trimmingCharacters(in: .whitespaces)
        guard let op = rest.first, op == "+" || op == "-" else {
            return nil
        }
        let rhs = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !rhs.isEmpty else { return nil }

        // 日期差：`2026-12-31 - 2026-01-01` / `2026-12-31 - today`
        if op == "-", let (rhsDate, trailing) = parseLeadingDateToken(rhs, now: now, calendar: cal),
           trailing.trimmingCharacters(in: .whitespaces).isEmpty {
            let days = cal.dateComponents([.day], from: rhsDate, to: lhsDate).day ?? 0
            let lhsStr = formatDateOnly(lhsDate, timeZone: timeZone)
            let rhsStr = formatDateOnly(rhsDate, timeZone: timeZone)
            return QuickCalcResult(
                title: L("%lld 天", Int64(days)),
                copyValue: "\(days)",
                subtitle: L("日期差 · %@ 到 %@ · Enter 复制", rhsStr, lhsStr),
                symbol: "calendar.badge.clock"
            )
        }

        // 日期偏移：`today + 30d` / `today - 7d` / `2026-12-31 + 10d`
        guard let (count, component) = parseDateOffset(rhs) else { return nil }
        let signedCount = op == "+" ? count : -count
        guard let resultDate = cal.date(byAdding: component, value: signedCount, to: lhsDate) else { return nil }
        let dateStr = formatDateOnly(resultDate, timeZone: timeZone)
        let weekday = formatWeekday(resultDate, timeZone: timeZone)
        let week = isoWeekInfo(resultDate, timeZone: timeZone).week
        return QuickCalcResult(
            title: dateStr,
            copyValue: dateStr,
            subtitle: L("%@ · 第 %ld 周 · Enter 复制", weekday, week),
            symbol: "calendar"
        )
    }

    private static func parseLeadingDateToken(
        _ lower: String,
        now: Date,
        calendar: Calendar
    ) -> (date: Date, rest: String)? {
        for keyword in inputKeywordsDateNowTokens where lower.hasPrefix(keyword) {
            let endIdx = lower.index(lower.startIndex, offsetBy: keyword.count)
            if endIdx == lower.endIndex || !lower[endIdx].isLetter && !lower[endIdx].isNumber {
                return (calendar.startOfDay(for: now), String(lower[endIdx...]))
            }
        }

        // 匹配 YYYY-MM-DD（后面不能直接粘连数字）
        let chars = Array(lower)
        guard chars.count >= 8 else { return nil }
        var idx = 0
        while idx < chars.count, idx < 4, chars[idx].isASCII && chars[idx].isNumber { idx += 1 }
        guard idx == 4, idx < chars.count, chars[idx] == "-" else { return nil }
        guard let year = Int(String(chars[0..<4])), (1...9999).contains(year) else { return nil }
        idx += 1

        let monthStart = idx
        while idx < chars.count, idx - monthStart < 2, chars[idx].isASCII && chars[idx].isNumber { idx += 1 }
        guard (1...2).contains(idx - monthStart), idx < chars.count, chars[idx] == "-" else { return nil }
        guard let month = Int(String(chars[monthStart..<idx])), (1...12).contains(month) else { return nil }
        idx += 1

        let dayStart = idx
        while idx < chars.count, idx - dayStart < 2, chars[idx].isASCII && chars[idx].isNumber { idx += 1 }
        guard (1...2).contains(idx - dayStart) else { return nil }
        guard let day = Int(String(chars[dayStart..<idx])), (1...31).contains(day) else { return nil }
        if idx < chars.count, chars[idx].isASCII && chars[idx].isNumber { return nil }

        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day], from: date)
        guard verified.year == year, verified.month == month, verified.day == day else { return nil }
        return (calendar.startOfDay(for: date), String(chars[idx...]))
    }

    private static func parseDateOffset(_ raw: String) -> (count: Int, component: Calendar.Component)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let chars = Array(trimmed)
        var idx = 0
        while idx < chars.count, chars[idx].isASCII && chars[idx].isNumber { idx += 1 }
        guard idx > 0, let count = Int(String(chars[0..<idx])), count <= 100_000 else { return nil }
        let unit = String(chars[idx...]).trimmingCharacters(in: .whitespaces)
        if inputKeywordsDateDayUnits.contains(unit) { return (count, .day) }
        if inputKeywordsDateWeekUnits.contains(unit) { return (count, .weekOfYear) }
        if inputKeywordsDateMonthUnits.contains(unit) { return (count, .month) }
        if inputKeywordsDateYearUnits.contains(unit) { return (count, .year) }
        return nil
    }

    private static func isBareISODate(_ query: String) -> Bool {
        let cal = Calendar(identifier: .gregorian)
        guard let (_, rest) = parseLeadingDateToken(query.lowercased(), now: Date(), calendar: cal) else {
            return false
        }
        return rest.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func formatDateOnly(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func formatWeekday(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = AppLanguage.uiLocale
        f.timeZone = timeZone
        f.dateFormat = "EEEE"
        return f.string(from: date)
    }

    private static func isoWeekInfo(_ date: Date, timeZone: TimeZone) -> (year: Int, week: Int, startStr: String, endStr: String) {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = timeZone
        let week = iso.component(.weekOfYear, from: date)
        let year = iso.component(.yearForWeekOfYear, from: date)
        let start = iso.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        let end = iso.date(byAdding: .day, value: 6, to: start) ?? date
        return (year, week, formatDateOnly(start, timeZone: timeZone), formatDateOnly(end, timeZone: timeZone))
    }

    // MARK: - Unix 时间戳

    private static func evaluateTimestamp(_ query: String, now: Date, timeZone: TimeZone) -> QuickCalcResult? {
        let lower = query.lowercased()
        if inputKeywordsTimestamp.contains(lower) {
            let sec = Int64(now.timeIntervalSince1970)
            let ms = Int64(now.timeIntervalSince1970 * 1000)
            return QuickCalcResult(
                title: "\(sec)",
                copyValue: "\(sec)",
                subtitle: L("当前时间戳（秒）· 毫秒 %lld · Enter 复制", ms),
                symbol: "clock.fill"
            )
        }

        guard query.allSatisfy(\.isNumber) else { return nil }
        if query.count == 10, let sec = Int64(query), sec >= 1_000_000_000 {
            let date = Date(timeIntervalSince1970: TimeInterval(sec))
            let local = formatDate(date, withMillis: false, timeZone: timeZone)
            let utc = formatISO8601(date)
            return QuickCalcResult(
                title: local,
                copyValue: local,
                subtitle: L("Unix 时间戳（秒）· %@ · Enter 复制", utc),
                symbol: "clock.fill"
            )
        }
        if query.count == 13, let ms = Int64(query), ms >= 1_000_000_000_000 {
            let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
            let local = formatDate(date, withMillis: true, timeZone: timeZone)
            let utc = formatISO8601(date)
            return QuickCalcResult(
                title: local,
                copyValue: local,
                subtitle: L("Unix 时间戳（毫秒）· %@ · Enter 复制", utc),
                symbol: "clock.fill"
            )
        }
        return nil
    }

    private static func formatDate(_ date: Date, withMillis: Bool, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = withMillis ? "yyyy-MM-dd HH:mm:ss.SSS" : "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    private static func formatISO8601(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }

    // MARK: - 进制转换

    private static func evaluateRadix(_ query: String) -> QuickCalcResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)

        // 显式转换：`255 to hex`, `0xff to bin`, `1024 转十六进制`
        if let (lhs, target) = splitConversion(lower),
           let value = parseIntegerLiteral(lhs) {
            let formatted: (String, String)?
            if inputKeywordsHex.contains(target) {
                formatted = ("0x" + String(value, radix: 16, uppercase: true), L("十六进制"))
            } else if inputKeywordsBin.contains(target) {
                formatted = ("0b" + String(value, radix: 2), L("二进制"))
            } else if inputKeywordsOct.contains(target) {
                formatted = ("0o" + String(value, radix: 8), L("八进制"))
            } else if inputKeywordsDec.contains(target) {
                formatted = (String(value, radix: 10), L("十进制"))
            } else {
                formatted = nil
            }
            if let (result, label) = formatted {
                return QuickCalcResult(
                    title: result,
                    copyValue: result,
                    subtitle: L("%@ · 十进制 %lld · Enter 复制", label, value),
                    symbol: "number.circle.fill"
                )
            }
        }

        // 字面量直显：`0xff`, `0b101010`, `0o755`
        if lower.hasPrefix("0x"), lower.count > 2, let value = Int64(lower.dropFirst(2), radix: 16) {
            let dec = String(value)
            let bin = "0b" + String(value, radix: 2)
            return QuickCalcResult(
                title: dec,
                copyValue: dec,
                subtitle: L("十六进制转十进制 · %@ · Enter 复制", bin),
                symbol: "number.circle.fill"
            )
        }
        if lower.hasPrefix("0b"), lower.count > 2, let value = Int64(lower.dropFirst(2), radix: 2) {
            let dec = String(value)
            let hex = "0x" + String(value, radix: 16, uppercase: true)
            return QuickCalcResult(
                title: dec,
                copyValue: dec,
                subtitle: L("二进制转十进制 · %@ · Enter 复制", hex),
                symbol: "number.circle.fill"
            )
        }
        if lower.hasPrefix("0o"), lower.count > 2, let value = Int64(lower.dropFirst(2), radix: 8) {
            let dec = String(value)
            let hex = "0x" + String(value, radix: 16, uppercase: true)
            return QuickCalcResult(
                title: dec,
                copyValue: dec,
                subtitle: L("八进制转十进制 · %@ · Enter 复制", hex),
                symbol: "number.circle.fill"
            )
        }
        return nil
    }

    private static func parseIntegerLiteral(_ text: String) -> Int64? {
        let s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("0x"), s.count > 2 { return Int64(s.dropFirst(2), radix: 16) }
        if s.hasPrefix("0b"), s.count > 2 { return Int64(s.dropFirst(2), radix: 2) }
        if s.hasPrefix("0o"), s.count > 2 { return Int64(s.dropFirst(2), radix: 8) }
        return Int64(s, radix: 10)
    }

    // MARK: - 单位换算

    private static func evaluateUnitConversion(_ query: String) -> QuickCalcResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard let (lhs, targetRaw) = splitConversion(lower) else { return nil }
        guard let (value, sourceUnit) = parseValueAndUnit(lhs) else { return nil }
        let targetUnit = targetRaw.trimmingCharacters(in: .whitespaces)
        guard !targetUnit.isEmpty else { return nil }

        // 温度单独处理（非线性）
        if let temp = convertTemperature(value, from: sourceUnit, to: targetUnit) {
            let num = formatNumber(temp.value)
            let display = "\(num) \(temp.label)"
            return QuickCalcResult(
                title: display,
                copyValue: "\(num)\(temp.label)",
                subtitle: L("温度换算 · Enter 复制"),
                symbol: "arrow.left.arrow.right.circle.fill"
            )
        }

        let groups: [[String: (factor: Double, label: String)]] = [
            // CSS（默认 1rem = 16px）
            [
                "px": (1, "px"),
                "rem": (16, "rem"),
                "em": (16, "em"),
                "pt": (4.0 / 3.0, "pt"),
            ],
            // 数据存储（1024 进制）
            [
                "b": (1, "B"),
                "byte": (1, "B"),
                "bytes": (1, "B"),
                "kb": (1024, "KB"),
                "mb": (1024 * 1024, "MB"),
                "gb": (1024 * 1024 * 1024, "GB"),
                "tb": (1024 * 1024 * 1024 * 1024, "TB"),
                "pb": (1024 * 1024 * 1024 * 1024 * 1024, "PB"),
            ],
            // 长度（米为基准）
            [
                "mm": (0.001, "mm"),
                "cm": (0.01, "cm"),
                "m": (1, "m"),
                "km": (1000, "km"),
                "in": (0.0254, "in"),
                "inch": (0.0254, "in"),
                "ft": (0.3048, "ft"),
                "yd": (0.9144, "yd"),
                "mi": (1609.344, "mi"),
            ],
            // 重量（克为基准）
            [
                "mg": (0.001, "mg"),
                "g": (1, "g"),
                "kg": (1000, "kg"),
                "t": (1_000_000, "t"),
                "oz": (28.349523125, "oz"),
                "lb": (453.59237, "lb"),
                "lbs": (453.59237, "lb"),
            ],
            // 时间（秒为基准）
            [
                "ms": (0.001, "ms"),
                "s": (1, "s"),
                "sec": (1, "s"),
                "min": (60, "min"),
                "m": (60, "min"),
                "h": (3600, "h"),
                "hr": (3600, "h"),
                "hour": (3600, "h"),
                "d": (86_400, "d"),
                "day": (86_400, "d"),
                "w": (604_800, "w"),
                "week": (604_800, "w"),
            ],
        ]

        for group in groups {
            if let from = group[sourceUnit], let to = group[targetUnit] {
                let converted = value * from.factor / to.factor
                guard converted.isFinite else { return nil }
                let num = formatNumber(converted)
                return QuickCalcResult(
                    title: "\(num) \(to.label)",
                    copyValue: "\(num)\(to.label)",
                    subtitle: L("单位换算 · Enter 复制"),
                    symbol: "arrow.left.arrow.right.circle.fill"
                )
            }
        }
        return nil
    }

    private static func convertTemperature(_ value: Double, from: String, to: String) -> (value: Double, label: String)? {
        func normalize(_ u: String) -> String? {
            switch u {
            case "c", "°c", "celsius": return "c"
            case "f", "°f", "fahrenheit": return "f"
            case "k", "kelvin": return "k"
            default: return nil
            }
        }
        guard let src = normalize(from), let dst = normalize(to) else { return nil }
        let celsius: Double = switch src {
        case "c": value
        case "f": (value - 32) * 5 / 9
        default: value - 273.15
        }
        switch dst {
        case "c": return (celsius, "°C")
        case "f": return (celsius * 9 / 5 + 32, "°F")
        default: return (celsius + 273.15, "K")
        }
    }

    private static func splitConversion(_ text: String) -> (String, String)? {
        for sep in inputKeywordsSeparators {
            if let range = text.range(of: sep) {
                let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !lhs.isEmpty, !rhs.isEmpty {
                    return (lhs, rhs)
                }
            }
        }
        return nil
    }

    private static func parseValueAndUnit(_ text: String) -> (Double, String)? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        var idx = s.startIndex
        if s[idx] == "+" || s[idx] == "-" { idx = s.index(after: idx) }
        var seenDigit = false
        var seenDot = false
        while idx < s.endIndex {
            let ch = s[idx]
            if ch.isNumber {
                seenDigit = true
                idx = s.index(after: idx)
            } else if ch == "." && !seenDot {
                seenDot = true
                idx = s.index(after: idx)
            } else {
                break
            }
        }
        guard seenDigit, let num = Double(s[..<idx]) else { return nil }
        let unit = s[idx...].trimmingCharacters(in: .whitespaces)
        guard !unit.isEmpty else { return nil }
        return (num, unit)
    }

    // MARK: - 数学表达式（递归下降解析器）

    private static func evaluateMath(_ query: String) -> QuickCalcResult? {
        guard !isBareISODate(query) else { return nil }
        let normalized = query
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "**", with: "^")

        var parser = MathParser(normalized)
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              parser.hasOperation,
              value.isFinite
        else { return nil }

        let copy = formatNumber(value)
        let display = formatDisplayNumber(value) ?? copy
        return QuickCalcResult(
            title: display,
            copyValue: copy,
            subtitle: L("计算结果 · Enter 复制"),
            symbol: "equal.circle.fill"
        )
    }

    static func formatNumber(_ value: Double) -> String {
        if value == 0 { return "0" }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9, abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }
        let s = String(format: "%.8f", value)
        var trimmed = s
        while trimmed.hasSuffix("0") { trimmed.removeLast() }
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed
    }

    private static func formatDisplayNumber(_ value: Double) -> String? {
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9, abs(rounded) >= 1000, abs(rounded) < 1e15 {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.maximumFractionDigits = 0
            return f.string(from: NSNumber(value: Int64(rounded)))
        }
        return nil
    }
}

/// 安全的递归下降算术表达式解析器（不依赖 NSExpression，避免非法输入抛 ObjC 异常）。
private struct MathParser {
    private let chars: [Character]
    private var index = 0
    private(set) var hasOperation = false

    init(_ text: String) {
        self.chars = Array(text)
    }

    var isAtEnd: Bool {
        var i = index
        while i < chars.count, chars[i].isWhitespace { i += 1 }
        return i == chars.count
    }

    private mutating func skipWhitespace() {
        while index < chars.count, chars[index].isWhitespace { index += 1 }
    }

    private mutating func peek() -> Character? {
        skipWhitespace()
        return index < chars.count ? chars[index] : nil
    }

    private mutating func consume(_ expected: Character) -> Bool {
        skipWhitespace()
        guard index < chars.count, chars[index] == expected else { return false }
        index += 1
        return true
    }

    mutating func parseExpression() -> Double? {
        guard var lhs = parseTerm() else { return nil }
        while let ch = peek(), ch == "+" || ch == "-" {
            index += 1
            hasOperation = true
            guard let rhs = parseTerm() else { return nil }
            lhs = ch == "+" ? lhs + rhs : lhs - rhs
        }
        return lhs
    }

    private mutating func parseTerm() -> Double? {
        guard var lhs = parsePower() else { return nil }
        while let ch = peek(), ch == "*" || ch == "/" || ch == "%" {
            if ch == "%" {
                // 如果 % 后面没有操作数（或是运算符/右括号/结尾），已在 parsePostfix 处理；这里仅作取模
                let saved = index
                index += 1
                if let rhs = parsePower() {
                    guard rhs != 0 else { return nil }
                    hasOperation = true
                    lhs = lhs.truncatingRemainder(dividingBy: rhs)
                } else {
                    index = saved
                    break
                }
            } else {
                index += 1
                hasOperation = true
                guard let rhs = parsePower() else { return nil }
                if ch == "/" {
                    guard rhs != 0 else { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
        }
        return lhs
    }

    private mutating func parsePower() -> Double? {
        guard let base = parseUnary() else { return nil }
        if consume("^") {
            hasOperation = true
            guard let exp = parsePower() else { return nil }
            return pow(base, exp)
        }
        return base
    }

    private mutating func parseUnary() -> Double? {
        if consume("+") { return parseUnary() }
        if consume("-") {
            guard let v = parseUnary() else { return nil }
            return -v
        }
        return parsePostfix()
    }

    private mutating func parsePostfix() -> Double? {
        guard var value = parsePrimary() else { return nil }
        while peek() == "%" {
            // 若 % 后紧跟数字或 '('，保留给 parseTerm 做取模
            let afterPercent = nextNonWhitespace(after: index)
            if let next = afterPercent, next.isNumber || next == "(" || next == "." {
                break
            }
            index += 1
            hasOperation = true
            value /= 100.0
        }
        return value
    }

    private func nextNonWhitespace(after pos: Int) -> Character? {
        var i = pos + 1
        while i < chars.count, chars[i].isWhitespace { i += 1 }
        return i < chars.count ? chars[i] : nil
    }

    private mutating func parsePrimary() -> Double? {
        guard let ch = peek() else { return nil }
        if ch == "(" {
            index += 1
            guard let inner = parseExpression(), consume(")") else { return nil }
            return inner
        }
        if ch.isNumber || ch == "." {
            return parseNumber()
        }
        if ch.isLetter {
            return parseIdentifierOrFunction()
        }
        return nil
    }

    private mutating func parseNumber() -> Double? {
        skipWhitespace()
        let start = index
        var seenDot = false
        while index < chars.count {
            let c = chars[index]
            if c.isNumber {
                index += 1
            } else if c == "." && !seenDot {
                seenDot = true
                index += 1
            } else {
                break
            }
        }
        let slice = String(chars[start..<index])
        return Double(slice)
    }

    private mutating func parseIdentifierOrFunction() -> Double? {
        skipWhitespace()
        let start = index
        while index < chars.count, chars[index].isLetter { index += 1 }
        let ident = String(chars[start..<index]).lowercased()
        switch ident {
        case "pi":
            hasOperation = true
            return Double.pi
        case "e":
            hasOperation = true
            return M_E
        case "sqrt", "abs", "sin", "cos", "tan", "log", "ln", "round", "floor", "ceil":
            guard consume("("), let arg = parseExpression(), consume(")") else { return nil }
            hasOperation = true
            switch ident {
            case "sqrt": return arg >= 0 ? sqrt(arg) : nil
            case "abs": return abs(arg)
            case "sin": return sin(arg)
            case "cos": return cos(arg)
            case "tan": return tan(arg)
            case "log": return arg > 0 ? log10(arg) : nil
            case "ln": return arg > 0 ? log(arg) : nil
            case "round": return arg.rounded()
            case "floor": return floor(arg)
            case "ceil": return ceil(arg)
            default: return nil
            }
        default:
            return nil
        }
    }
}

struct QuickCalculatorRow: View {
    let result: QuickCalcResult
    let selected: Bool
    let expanded: Bool
    let copy: () -> Void
    var body: some View {
        Button(action: copy) {
            HoverReader { hovering in
                let iconSize = FileSearchRowStyle.iconSize(expanded: expanded)
                HStack(spacing: FileSearchRowStyle.spacing) {
                    if let color = result.colorPreview {
                        ClipboardColorSwatch(color: color, cornerRadius: 6)
                            .frame(width: iconSize, height: iconSize)
                            .accessibilityHidden(true)
                    } else {
                        IconBadge(symbol: result.symbol, tint: .orange, size: iconSize)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title)
                            .font(.system(size: expanded ? 13.5 : 14, weight: .semibold))
                            .monospacedDigit()
                        Text(result.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .opacity(selected || hovering ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .modifier(FileSearchRowStyle(expanded: expanded, selected: selected, hovering: hovering))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
