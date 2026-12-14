// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ClipboardCaseStyle: String, CaseIterable, Equatable {
    case uppercase
    case lowercase
    case titleCase
    case camelCase
    case snakeCase
}

enum ClipboardTransformKind: String, CaseIterable, Identifiable, Equatable {
    case mergePDFLineBreaks
    case formatJSON
    case minifyJSON
    case base64Encode
    case base64Decode
    case urlEncode
    case urlDecode
    case extractURLs
    case extractEmails
    case trimBlankLines
    case caseUppercase
    case caseLowercase
    case caseTitleCase
    case caseCamelCase
    case caseSnakeCase

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mergePDFLineBreaks: L("合并 PDF 断行")
        case .formatJSON: L("格式化 JSON")
        case .minifyJSON: L("压缩 JSON")
        case .base64Encode: L("Base64 编码")
        case .base64Decode: L("Base64 解码")
        case .urlEncode: L("URL 编码")
        case .urlDecode: L("URL 解码")
        case .extractURLs: L("提取全部链接")
        case .extractEmails: L("提取全部邮箱")
        case .trimBlankLines: L("去除多余空行")
        case .caseUppercase: L("全部大写 (UPPER)")
        case .caseLowercase: L("全部小写 (lower)")
        case .caseTitleCase: L("词首大写 (Title)")
        case .caseCamelCase: L("驼峰命名 (camelCase)")
        case .caseSnakeCase: L("蛇形命名 (snake_case)")
        }
    }
}

/// 纯本地剪贴板文本与图片智能转换工具。
enum ClipboardTransforms {
    private static let urlUnreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let emailRegex = try? NSRegularExpression(
        pattern: #"[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
    )
    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    // MARK: - 文本转换

    /// 合并 PDF 复制出来的硬换行，保留空行段落分隔，并自动处理英文连字符断词与中英文间距。
    static func mergePDFLineBreaks(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let normalized = normalizeLineEndings(text)
        let rawLines = normalized.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" })
            .map(String.init)

        var paragraphs: [[String]] = []
        var current: [String] = []
        for line in rawLines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }
        guard !paragraphs.isEmpty else { return "" }

        return paragraphs.map(joinParagraphLines).joined(separator: "\n\n")
    }

    private static func joinParagraphLines(_ lines: [String]) -> String {
        var result = ""
        for rawLine in lines {
            let trimmedRight = trimTrailingHorizontalWhitespace(rawLine)
            let piece = trimLeadingHorizontalWhitespace(trimmedRight)
            guard !piece.isEmpty else { continue }
            if result.isEmpty {
                result = piece
                continue
            }
            // 处理英文单词行尾连字符断词（如 "inter-\nnational" -> "international"）
            if result.hasSuffix("-"),
               result.count >= 2,
               let beforeHyphen = result.dropLast().last,
               beforeHyphen.isASCII && beforeHyphen.isLetter,
               let firstChar = piece.first,
               firstChar.isASCII && firstChar.isLetter {
                result.removeLast()
                result += piece
                continue
            }
            if let lastScalar = result.unicodeScalars.last,
               let firstScalar = piece.unicodeScalars.first,
               isCJKOrCJKPunctuation(lastScalar) || isCJKOrCJKPunctuation(firstScalar) {
                result += piece
            } else {
                result += " " + piece
            }
        }
        return result
    }

    static func isValidJSON(_ text: String) -> Bool {
        parseJSON(text) != nil
    }

    static func formatJSON(_ text: String) -> String? {
        guard let object = parseJSON(text),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let formatted = String(data: data, encoding: .utf8)
        else { return nil }
        return formatted
    }

    static func minifyJSON(_ text: String) -> String? {
        guard let object = parseJSON(text),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let minified = String(data: data, encoding: .utf8)
        else { return nil }
        return minified
    }

    static func base64Encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    static func base64Decode(_ text: String) -> String? {
        let stripped = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard stripped.count >= 4,
              !stripped.contains(where: \.isWhitespace) else { return nil }

        let hasStandardChars = stripped.contains("+") || stripped.contains("/")
        let hasURLSafeChars = stripped.contains("-") || stripped.contains("_")
        if hasStandardChars && hasURLSafeChars { return nil }

        var candidate = stripped
        if hasURLSafeChars {
            candidate = candidate
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
        }
        guard candidate.unicodeScalars.allSatisfy({
            ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122)
                || ($0.value >= 48 && $0.value <= 57)
                || $0 == "+" || $0 == "/" || $0 == "="
        }) else { return nil }

        let remainder = candidate.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            candidate += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: candidate),
              !data.isEmpty,
              let decoded = String(data: data, encoding: .utf8),
              !containsControlCharacters(decoded)
        else { return nil }
        return decoded
    }

    static func urlEncode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: urlUnreserved) ?? text
    }

    static func urlDecode(_ text: String) -> String? {
        text.removingPercentEncoding
    }

    static func extractURLs(_ text: String) -> [String] {
        guard let detector = linkDetector, !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<String>()
        var results: [String] = []
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange])
            let lower = raw.lowercased()
            // 仅提取明确的 http(s):// 或 www. 链接，避免将代码文件名（如 main.py）误判为域名
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") else {
                continue
            }
            let normalized = lower.hasPrefix("www.") ? "https://\(raw)" : raw
            if seen.insert(normalized).inserted {
                results.append(normalized)
            }
        }
        return results
    }

    static func extractEmails(_ text: String) -> [String] {
        guard let regex = emailRegex, !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<String>()
        var results: [String] = []
        for match in regex.matches(in: text, options: [], range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let email = String(text[swiftRange])
            if seen.insert(email.lowercased()).inserted {
                results.append(email)
            }
        }
        return results
    }

    /// 去除首尾空白行，并将连续多个空行压缩为单个空行。
    static func trimBlankLines(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let normalized = normalizeLineEndings(text)
        let lines = normalized.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" })
            .map(String.init)

        var output: [String] = []
        var sawContent = false
        var pendingBlank = false
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if sawContent { pendingBlank = true }
            } else {
                if pendingBlank {
                    output.append("")
                    pendingBlank = false
                }
                output.append(line)
                sawContent = true
            }
        }
        return output.joined(separator: "\n")
    }

    static func convertCase(_ text: String, style: ClipboardCaseStyle) -> String {
        switch style {
        case .uppercase:
            return text.uppercased()
        case .lowercase:
            return text.lowercased()
        case .titleCase:
            return text.localizedCapitalized
        case .camelCase:
            return transformLineByLine(text) { words in
                guard let first = words.first else { return "" }
                let head = first.lowercased()
                let tail = words.dropFirst().map { word -> String in
                    guard let c = word.first else { return "" }
                    return String(c).uppercased() + word.dropFirst().lowercased()
                }
                return ([head] + tail).joined()
            }
        case .snakeCase:
            return transformLineByLine(text) { words in
                words.map { $0.lowercased() }.joined(separator: "_")
            }
        }
    }

    static func availableActions(for text: String) -> [ClipboardTransformKind] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var actions: [ClipboardTransformKind] = []
        let normalized = normalizeLineEndings(text)

        if text.contains("\n") || text.contains("\r") {
            if mergePDFLineBreaks(text) != normalized {
                actions.append(.mergePDFLineBreaks)
            }
            if trimBlankLines(text) != normalized {
                actions.append(.trimBlankLines)
            }
        }

        if isValidJSON(text) {
            if let formatted = formatJSON(text), formatted != trimmed {
                actions.append(.formatJSON)
            }
            if let minified = minifyJSON(text), minified != trimmed {
                actions.append(.minifyJSON)
            }
        }

        let urls = extractURLs(text)
        if !urls.isEmpty && (urls.count > 1 || urls[0] != trimmed) {
            actions.append(.extractURLs)
        }
        let emails = extractEmails(text)
        if !emails.isEmpty && (emails.count > 1 || emails[0] != trimmed) {
            actions.append(.extractEmails)
        }

        if (trimmed.count >= 8 || trimmed.contains("=")),
           !trimmed.contains(where: \.isWhitespace),
           base64Decode(text) != nil {
            actions.append(.base64Decode)
        }
        if trimmed.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil,
           let decoded = urlDecode(trimmed), decoded != trimmed {
            actions.append(.urlDecode)
        }

        if text.utf8.count <= 65_536 {
            actions.append(.base64Encode)
        }
        if text.utf8.count <= 16_384 {
            actions.append(.urlEncode)
        }

        if text.utf8.count <= 4_096,
           text.unicodeScalars.contains(where: { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }) {
            let caseKinds: [ClipboardTransformKind] = [
                .caseUppercase, .caseLowercase, .caseTitleCase, .caseCamelCase, .caseSnakeCase,
            ]
            for kind in caseKinds where apply(kind, to: text) != text {
                actions.append(kind)
            }
        }

        return actions
    }

    static func apply(_ kind: ClipboardTransformKind, to text: String) -> String? {
        switch kind {
        case .mergePDFLineBreaks: return mergePDFLineBreaks(text)
        case .formatJSON: return formatJSON(text)
        case .minifyJSON: return minifyJSON(text)
        case .base64Encode: return base64Encode(text)
        case .base64Decode: return base64Decode(text)
        case .urlEncode: return urlEncode(text)
        case .urlDecode: return urlDecode(text)
        case .extractURLs:
            let urls = extractURLs(text)
            return urls.isEmpty ? nil : urls.joined(separator: "\n")
        case .extractEmails:
            let emails = extractEmails(text)
            return emails.isEmpty ? nil : emails.joined(separator: "\n")
        case .trimBlankLines: return trimBlankLines(text)
        case .caseUppercase: return convertCase(text, style: .uppercase)
        case .caseLowercase: return convertCase(text, style: .lowercase)
        case .caseTitleCase: return convertCase(text, style: .titleCase)
        case .caseCamelCase: return convertCase(text, style: .camelCase)
        case .caseSnakeCase: return convertCase(text, style: .snakeCase)
        }
    }

    // MARK: - 图片压缩与缩放

    /// 将图片压缩为轻量 JPEG 数据，透明区域铺白底避免出现黑底；`maxScale1x > 1.05` 时同时按比例缩至 1x 逻辑像素。
    static func compressedJPEGData(
        from pngOrImageData: Data,
        quality: CGFloat = 0.82,
        maxScale1x: CGFloat = 1.0
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(pngOrImageData as CFData, nil),
              let rawImage = orientedCGImage(from: source) else { return nil }

        let scale = maxScale1x > 1.05 ? maxScale1x : 1.0
        let targetW = max(1, Int((CGFloat(rawImage.width) / scale).rounded()))
        let targetH = max(1, Int((CGFloat(rawImage.height) / scale).rounded()))
        let flattened = flattenToOpaqueRGB(rawImage, width: targetW, height: targetH) ?? rawImage

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let clampedQuality = min(max(quality, 0.05), 1.0)
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
        ]
        if scale > 1.05 {
            props[kCGImagePropertyDPIWidth] = 72
            props[kCGImagePropertyDPIHeight] = 72
        }
        CGImageDestinationAddImage(dest, flattened, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }

    /// 将 HiDPI 图片按逻辑缩放比例降采样为 1x PNG（72 DPI）。
    static func downscaledPNG1x(from imageData: Data, scale: CGFloat) -> Data? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let rawImage = orientedCGImage(from: source) else { return nil }

        let factor = scale > 1.05 ? scale : 1.0
        let targetW = max(1, Int((CGFloat(rawImage.width) / factor).rounded()))
        let targetH = max(1, Int((CGFloat(rawImage.height) / factor).rounded()))

        let finalImage: CGImage
        if factor > 1.05 && (targetW != rawImage.width || targetH != rawImage.height) {
            guard let resized = resizeImage(rawImage, width: targetW, height: targetH) else { return nil }
            finalImage = resized
        } else {
            finalImage = rawImage
        }

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72,
            kCGImagePropertyDPIHeight: 72,
        ]
        CGImageDestinationAddImage(dest, finalImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }

    // MARK: - 私有辅助

    private static func parseJSON(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [])
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func trimLeadingHorizontalWhitespace(_ s: String) -> String {
        var idx = s.startIndex
        while idx < s.endIndex, s[idx] == " " || s[idx] == "\t" {
            idx = s.index(after: idx)
        }
        return String(s[idx...])
    }

    private static func trimTrailingHorizontalWhitespace(_ s: String) -> String {
        var idx = s.endIndex
        while idx > s.startIndex {
            let prev = s.index(before: idx)
            if s[prev] == " " || s[prev] == "\t" {
                idx = prev
            } else {
                break
            }
        }
        return String(s[..<idx])
    }

    private static func isCJKOrCJKPunctuation(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
    }

    private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value < 0x20 && scalar != "\t" && scalar != "\n" && scalar != "\r")
                || scalar.value == 0x7F
        }
    }

    private static func transformLineByLine(_ text: String, transform: ([String]) -> String) -> String {
        let normalized = normalizeLineEndings(text)
        let lines = normalized.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" })
        return lines.map { line -> String in
            let words = identifierWords(in: String(line))
            return words.isEmpty ? String(line) : transform(words)
        }.joined(separator: "\n")
    }

    private static func identifierWords(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if !(ch.isLetter || ch.isNumber) {
                if !current.isEmpty {
                    words.append(current)
                    current = ""
                }
                continue
            }
            if !current.isEmpty, let prev = current.last {
                let nextIsLower = (i + 1 < chars.count) && chars[i + 1].isLowercase
                let camelSplit = (prev.isLowercase || prev.isNumber) && ch.isUppercase
                let acronymSplit = prev.isUppercase && ch.isUppercase && nextIsLower
                if camelSplit || acronymSplit {
                    words.append(current)
                    current = ""
                }
            }
            current.append(ch)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func orientedCGImage(from source: CGImageSource) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        if orientation == 1 {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if max(width, height) > 0 {
            options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func outputColorSpace(for image: CGImage) -> CGColorSpace {
        let fallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let space = image.colorSpace,
              space.model == .rgb,
              space.supportsOutput,
              !CGColorSpaceUsesExtendedRange(space) else {
            return fallback
        }
        return space
    }

    private static func flattenToOpaqueRGB(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let space = outputColorSpace(for: image)
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func resizeImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let space = outputColorSpace(for: image)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
