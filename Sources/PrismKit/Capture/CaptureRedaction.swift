// SPDX-License-Identifier: MIT

import Foundation
import Vision

enum CaptureRedaction {
    enum RedactionStyle: String, Codable, CaseIterable, Identifiable {
        case solid
        case mosaic
        case blur

        var id: String { rawValue }

        var title: String {
            switch self {
            case .solid: L("实心遮挡")
            case .mosaic: L("像素马赛克")
            case .blur: L("高斯模糊")
            }
        }

        var symbol: String {
            switch self {
            case .solid: "rectangle.fill"
            case .mosaic: "checkerboard.rectangle"
            case .blur: "drop.halffull"
            }
        }
    }

    static let queue = DispatchQueue(label: "PrismKit.CaptureRedaction", qos: .userInitiated)

    private static let contacts: NSRegularExpression = {
        let mailbox = #"(?<![a-z0-9._%+@-])[a-z0-9_%+-]+(?:\.[a-z0-9_%+-]+)*[\p{Zs}]?@[\p{Zs}]?"#
        let label = #"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?"#
        // 快速识别偶尔会在域名的点后插入空格。先匹配连续域名，以免把下一句也框进去。
        let domain = #"(?:(?:\#(label)\.)+[a-z]{2,}|(?:\#(label)\.[\p{Zs}]?)+[a-z]{2,})(?![a-z0-9@-])"#
        let mobile = #"(?<![a-z0-9+@])(?:\+86[\p{Zs}-]*)?1[3-9][0-9][\p{Zs}-]?[0-9]{4}[\p{Zs}-]?[0-9]{4}(?![a-z0-9@])"#
        return try! NSRegularExpression(pattern: "\(mailbox)\(domain)|\(mobile)", options: [.caseInsensitive])
    }()

    private static let chineseIDRegex: NSRegularExpression = {
        let pattern = #"(?<![0-9A-Za-z])[1-9][0-9]{5}(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])[0-9]{3}[0-9Xx](?![0-9A-Za-z])"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    private static let bankCardRegex: NSRegularExpression = {
        let pattern = #"(?<![0-9A-Za-z.@_-])(?:[0-9]{4,6}(?:[\p{Zs}-][0-9]{3,7}){2,4}|[0-9]{16,19})(?![0-9A-Za-z.@_-])"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    private static let tokenRegex: NSRegularExpression = {
        let pattern = #"(?<![A-Za-z0-9_-])(?:eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,})(?![A-Za-z0-9_-])"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    private static let ipv4Regex: NSRegularExpression = {
        let octet = #"(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])"#
        let pattern = #"(?<![0-9A-Za-z._])(?:\#(octet)\.){3}\#(octet)(?![0-9A-Za-z_]|\.[0-9A-Za-z])"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    static func contactRanges(in line: String) -> [Range<String.Index>] {
        contacts.matches(in: line, range: NSRange(line.startIndex..., in: line))
            .compactMap { Range($0.range, in: line) }
    }

    static func sensitiveRanges(in line: String) -> [Range<String.Index>] {
        guard !line.isEmpty else { return [] }
        let fullRange = NSRange(line.startIndex..., in: line)
        var candidates: [Range<String.Index>] = contactRanges(in: line)

        for match in chineseIDRegex.matches(in: line, range: fullRange) {
            guard let range = Range(match.range, in: line),
                  isValidChineseID(String(line[range])) else { continue }
            candidates.append(range)
        }

        for match in bankCardRegex.matches(in: line, range: fullRange) {
            guard let range = Range(match.range, in: line),
                  isValidBankCard(String(line[range])) else { continue }
            candidates.append(range)
        }

        for match in tokenRegex.matches(in: line, range: fullRange) {
            if let range = Range(match.range, in: line) {
                candidates.append(range)
            }
        }

        for match in ipv4Regex.matches(in: line, range: fullRange) {
            if let range = Range(match.range, in: line) {
                candidates.append(range)
            }
        }

        guard candidates.count > 1 else { return candidates }
        let sorted = candidates.sorted {
            if $0.lowerBound != $1.lowerBound { return $0.lowerBound < $1.lowerBound }
            return $0.upperBound > $1.upperBound
        }
        var merged: [Range<String.Index>] = []
        merged.reserveCapacity(sorted.count)
        for range in sorted {
            if let last = merged.last, range.lowerBound < last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound ..< range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// GB 11643-1999 18位身份证号校验（含出生日期与 Mod 11-2 校验码）。
    private static func isValidChineseID(_ raw: String) -> Bool {
        let chars = Array(raw)
        guard chars.count == 18 else { return false }
        var digits: [Int] = []
        digits.reserveCapacity(17)
        for char in chars.prefix(17) {
            guard char.isASCII, let val = char.wholeNumberValue else { return false }
            digits.append(val)
        }
        let year = digits[6] * 1000 + digits[7] * 100 + digits[8] * 10 + digits[9]
        let month = digits[10] * 10 + digits[11]
        let day = digits[12] * 10 + digits[13]
        guard (1...12).contains(month) else { return false }
        let maxDay: Int
        switch month {
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard day >= 1 && day <= maxDay else { return false }

        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checkMap: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        let sum = zip(digits, weights).reduce(0) { $0 + $1.0 * $1.1 }
        let expected = checkMap[sum % 11]
        return Character(chars[17].uppercased()) == expected
    }

    /// 16–19 位银行卡号 Luhn 模 10 校验。
    private static func isValidBankCard(_ raw: String) -> Bool {
        let digits = raw.compactMap { ch -> Int? in
            guard ch.isASCII else { return nil }
            return ch.wholeNumberValue
        }
        guard (16...19).contains(digits.count), digits.contains(where: { $0 != 0 }) else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    /// 返回图片坐标（左下为原点），向外留出余量并对齐实际像素。
    /// 打包版自动通过短命子进程执行，支持取消且不在主进程常驻 Vision 模型。
    static func recognize(in image: CGImage, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> [CGRect] {
        try ContentExtractor.recognizeRedactionInSubprocess(in: image, isCancelled: isCancelled)
    }

    static func recognizeInProcess(in image: CGImage) throws -> [CGRect] {
        try autoreleasepool {
            let request = VNRecognizeTextRequest()
            // 目标都是 ASCII。快速识别能定位字符，并避免首次编译识别模型拖慢操作。
            request.recognitionLevel = .fast
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            return (request.results ?? []).flatMap { observation -> [CGRect] in
                guard let text = observation.topCandidates(1).first else { return [] }
                return sensitiveRanges(in: text.string).compactMap { range in
                    let normalized = (try? text.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                    let box = VNImageRectForNormalizedRect(normalized, image.width, image.height)
                    let margin = max(2, box.height * 0.16)
                    let padded = box.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
                    return padded.isEmpty ? nil : padded
                }
            }
        }
    }
}
