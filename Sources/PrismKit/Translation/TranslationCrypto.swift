// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// 翻译服务签名与编码纯函数集合（仅使用 Apple 原生 CryptoKit）。
enum TranslationCrypto {
    /// 严格 RFC 3986 非保留字符集（仅 ASCII 字母数字与 `-._~`，确保中文及符号均按 UTF-8 编码）。
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func rfc3986Encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
    }

    static func formURLEncoded(_ items: [(String, String)]) -> Data {
        let query = items
            .map { "\(rfc3986Encode($0.0))=\(rfc3986Encode($0.1))" }
            .joined(separator: "&")
        return Data(query.utf8)
    }

    static func md5Hex(_ value: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(value.utf8))
        return hexString(digest)
    }

    static func sha256Hex(_ data: Data) -> String {
        hexString(SHA256.hash(data: data))
    }

    static func sha256Hex(_ value: String) -> String {
        sha256Hex(Data(value.utf8))
    }

    static func hmacSHA256(key: Data, data: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symKey)
        return Data(mac)
    }

    static func hmacSHA256Hex(key: Data, data: Data) -> String {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symKey)
        return hexString(mac)
    }

    static func hmacSHA1Base64(key: Data, data: Data) -> String {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: data, using: symKey)
        return Data(mac).base64EncodedString()
    }

    /// 百度翻译 MD5 签名：`md5(appid + q + salt + secretKey)`（`q` 不做 URL 编码）。
    static func baiduSign(appID: String, query: String, salt: String, secretKey: String) -> String {
        md5Hex(appID + query + salt + secretKey)
    }

    /// 有道智云 v3 截断规则：长度 <= 20 返回原文；否则返回前 10 字符 + 总字符数 + 后 10 字符。
    static func youdaoTruncate(_ query: String) -> String {
        let chars = Array(query)
        guard chars.count > 20 else { return query }
        let head = String(chars.prefix(10))
        let tail = String(chars.suffix(10))
        return "\(head)\(chars.count)\(tail)"
    }

    /// 有道智云 v3 签名：`sha256(appKey + truncate(q) + salt + curtime + appSecret)`。
    static func youdaoSign(appKey: String, query: String, salt: String, curtime: String, appSecret: String) -> String {
        let input = youdaoTruncate(query)
        return sha256Hex(appKey + input + salt + curtime + appSecret)
    }

    /// 腾讯云 API 3.0 TC3-HMAC-SHA256 Authorization 请求头。
    static func tencentTC3Authorization(
        secretId: String,
        secretKey: String,
        host: String,
        service: String,
        action: String,
        contentType: String,
        payload: Data,
        timestamp: Int
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))

        let canonicalHeaders = "content-type:\(contentType.lowercased())\nhost:\(host.lowercased())\nx-tc-action:\(action.lowercased())\n"
        let signedHeaders = "content-type;host;x-tc-action"
        let hashedPayload = sha256Hex(payload)
        let canonicalRequest = "POST\n/\n\n\(canonicalHeaders)\n\(signedHeaders)\n\(hashedPayload)"

        let credentialScope = "\(date)/\(service)/tc3_request"
        let stringToSign = "TC3-HMAC-SHA256\n\(timestamp)\n\(credentialScope)\n\(sha256Hex(canonicalRequest))"

        let secretDate = hmacSHA256(key: Data("TC3\(secretKey)".utf8), data: Data(date.utf8))
        let secretService = hmacSHA256(key: secretDate, data: Data(service.utf8))
        let secretSigning = hmacSHA256(key: secretService, data: Data("tc3_request".utf8))
        let signature = hmacSHA256Hex(key: secretSigning, data: Data(stringToSign.utf8))

        return "TC3-HMAC-SHA256 Credential=\(secretId)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
    }

    /// 阿里云 OpenAPI RPC v2 规范化查询串（不含 Signature，按 UTF-8 字节升序排列）。
    static func aliyunCanonicalQuery(_ parameters: [String: String]) -> String {
        parameters
            .filter { $0.key != "Signature" }
            .sorted { Data($0.key.utf8).lexicographicallyPrecedes(Data($1.key.utf8)) }
            .map { "\(rfc3986Encode($0.key))=\(rfc3986Encode($0.value))" }
            .joined(separator: "&")
    }

    /// 阿里云 OpenAPI RPC v2 签名（HMAC-SHA1 + Base64）。
    static func aliyunRPCSignature(
        method: String = "POST",
        parameters: [String: String],
        accessKeySecret: String
    ) -> String {
        let canonicalQuery = aliyunCanonicalQuery(parameters)
        let stringToSign = "\(method.uppercased())&%2F&\(rfc3986Encode(canonicalQuery))"
        return hmacSHA1Base64(key: Data("\(accessKeySecret)&".utf8), data: Data(stringToSign.utf8))
    }

    /// 生成已签名并完成表单编码的阿里云 POST 请求体。
    static func aliyunSignedFormBody(
        method: String = "POST",
        parameters: [String: String],
        accessKeySecret: String
    ) -> Data {
        let canonicalQuery = aliyunCanonicalQuery(parameters)
        let signature = aliyunRPCSignature(
            method: method,
            parameters: parameters,
            accessKeySecret: accessKeySecret
        )
        return Data("\(canonicalQuery)&Signature=\(rfc3986Encode(signature))".utf8)
    }

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
