// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation
import Security

/// 扫码互传的内存级自签名 TLS 身份（不写入钥匙串，不弹系统密码框）。
struct PhoneShareTLSIdentity {
    let identity: SecIdentity
    let certificateDER: Data
    let fingerprintSHA256: String

    var shortFingerprint: String {
        String(fingerprintSHA256.prefix(16))
    }

    var formattedShortFingerprint: String {
        let upper = shortFingerprint.uppercased()
        var groups: [String] = []
        var idx = upper.startIndex
        while idx < upper.endIndex {
            let next = upper.index(idx, offsetBy: 4, limitedBy: upper.endIndex) ?? upper.endIndex
            groups.append(String(upper[idx..<next]))
            idx = next
        }
        return groups.joined(separator: "-")
    }
}

enum PhoneShareTLSError: Error, LocalizedError {
    case keyGenerationFailed(String)
    case publicKeyExportFailed(String)
    case signingFailed(String)
    case certificateCreationFailed
    case identityCreationFailed

    var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let detail):
            return "TLS key generation failed: \(detail)"
        case .publicKeyExportFailed(let detail):
            return "TLS public key export failed: \(detail)"
        case .signingFailed(let detail):
            return "TLS certificate signing failed: \(detail)"
        case .certificateCreationFailed:
            return "TLS certificate creation failed"
        case .identityCreationFailed:
            return "TLS identity creation failed"
        }
    }
}

/// 扫码互传的 TLS 身份生成与 v2 证书绑定双向认证原语（TLS 1.2/1.3 + HMAC-SHA256 双向认证 + 6 位 SAS 核验码）。
enum PhoneShareCrypto {
    static let uploadChunkSize = 4 * 1024 * 1024
    static let streamReadBufferSize = 256 * 1024
    static let maxFailedAuthAttempts = 5
    static let maxFailedPinAttempts = maxFailedAuthAttempts
    static let challengeTTL: TimeInterval = 45
    static let ticketTTL: TimeInterval = 90

    // MARK: - 随机密钥、nonce 与安全码生成

    static func makeQRKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    static func makePIN() -> String {
        let bound: UInt32 = 1_000_000
        let limit = (UInt32.max / bound) * bound
        var value: UInt32 = 0
        repeat {
            var bytes = [UInt8](repeating: 0, count: 4)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            value = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
        } while value >= limit
        return String(format: "%06u", value % bound)
    }

    static func makeChallenge() -> String {
        makeRandomHex(byteCount: 16)
    }

    static func makeClientNonce() -> String {
        makeRandomHex(byteCount: 16)
    }

    static func makeSessionID() -> String {
        makeRandomHex(byteCount: 16)
    }

    static func makeUploadID() -> String {
        makeRandomHex(byteCount: 16)
    }

    static func makeDownloadTicket() -> String {
        makeRandomHex(byteCount: 16)
    }

    private static func makeRandomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexEncode(_ data: some Sequence<UInt8>) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 内存级 ECDSA P-256 自签名 TLS 证书

    static func makeTLSIdentity(lanIPs: [String]) throws -> PhoneShareTLSIdentity {
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &error) else {
            let msg = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown"
            throw PhoneShareTLSError.keyGenerationFailed(msg)
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw PhoneShareTLSError.publicKeyExportFailed("missing public key")
        }
        guard let publicKeyData = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            let msg = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown"
            throw PhoneShareTLSError.publicKeyExportFailed(msg)
        }

        let sigAlg = derSequence([derOID([1, 2, 840, 10045, 4, 3, 2])]) // ecdsa-with-SHA256
        let commonName = derSequence([
            derSet([
                derSequence([
                    derOID([2, 5, 4, 3]),
                    derTLV(0x0C, Data("PrismKit PhoneShare".utf8)),
                ]),
            ]),
        ])
        let now = Date()
        let validity = derSequence([
            derUTCTime(now.addingTimeInterval(-3600)),
            derUTCTime(now.addingTimeInterval(7 * 86_400)),
        ])
        let spki = derSequence([
            derSequence([
                derOID([1, 2, 840, 10045, 2, 1]), // id-ecPublicKey
                derOID([1, 2, 840, 10045, 3, 1, 7]), // prime256v1
            ]),
            derBitString(publicKeyData),
        ])

        var sanEntries: [Data] = [
            derTLV(0x82, Data("localhost".utf8)), // dNSName
        ]
        var seenIPs = Set<String>()
        for candidate in ["127.0.0.1"] + lanIPs {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenIPs.insert(trimmed).inserted,
                  let ipv4 = ipv4Bytes(trimmed) else { continue }
            sanEntries.append(derTLV(0x87, ipv4)) // iPAddress
        }

        let basicConstraints = derSequence([
            derOID([2, 5, 29, 19]),
            derTLV(0x01, Data([0xFF])), // critical = TRUE
            derTLV(0x04, derSequence([])),
        ])
        let keyUsage = derSequence([
            derOID([2, 5, 29, 15]),
            derTLV(0x01, Data([0xFF])), // critical = TRUE
            derTLV(0x04, derTLV(0x03, Data([0x07, 0x80]))), // digitalSignature
        ])
        let extendedKeyUsage = derSequence([
            derOID([2, 5, 29, 37]),
            derTLV(0x04, derSequence([derOID([1, 3, 6, 1, 5, 5, 7, 3, 1])])), // serverAuth
        ])
        let subjectAltName = derSequence([
            derOID([2, 5, 29, 17]),
            derTLV(0x04, derSequence(sanEntries)),
        ])
        let extensions = derTLV(0xA3, derSequence([
            basicConstraints,
            keyUsage,
            extendedKeyUsage,
            subjectAltName,
        ]))

        var serialBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        serialBytes[0] &= 0x7F
        if serialBytes[0] == 0 {
            serialBytes[0] = 1
        }

        let tbsCertificate = derSequence([
            derTLV(0xA0, derInteger(Data([0x02]))), // X.509 v3
            derInteger(Data(serialBytes)),
            sigAlg,
            commonName,
            validity,
            commonName,
            spki,
            extensions,
        ])

        guard let signature = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            tbsCertificate as CFData,
            &error
        ) as Data? else {
            let msg = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown"
            throw PhoneShareTLSError.signingFailed(msg)
        }

        let certificateDER = derSequence([
            tbsCertificate,
            sigAlg,
            derBitString(signature),
        ])

        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw PhoneShareTLSError.certificateCreationFailed
        }
        guard let identity = SecIdentityCreate(nil, certificate, privateKey) else {
            throw PhoneShareTLSError.identityCreationFailed
        }

        let fingerprint = hexEncode(SHA256.hash(data: certificateDER))
        return PhoneShareTLSIdentity(
            identity: identity,
            certificateDER: certificateDER,
            fingerprintSHA256: fingerprint
        )
    }

    private static func ipv4Bytes(_ ip: String) -> Data? {
        var addr = in_addr()
        guard ip.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return withUnsafeBytes(of: &addr) { Data($0) }
    }

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var bytes: [UInt8] = []
        var value = length
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    private static func derTLV(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        out.append(derLength(body.count))
        out.append(body)
        return out
    }

    private static func derSequence(_ parts: [Data]) -> Data {
        var body = Data()
        for part in parts {
            body.append(part)
        }
        return derTLV(0x30, body)
    }

    private static func derSet(_ parts: [Data]) -> Data {
        var body = Data()
        for part in parts {
            body.append(part)
        }
        return derTLV(0x31, body)
    }

    private static func derInteger(_ raw: Data) -> Data {
        var bytes = raw
        while bytes.count > 1 && bytes.first == 0 && (bytes[bytes.startIndex + 1] & 0x80) == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0, at: 0)
        }
        return derTLV(0x02, bytes)
    }

    private static func derOID(_ arcs: [UInt64]) -> Data {
        guard arcs.count >= 2 else { return derTLV(0x06, Data()) }
        var out = Data([UInt8(arcs[0] * 40 + arcs[1])])
        for arc in arcs.dropFirst(2) {
            var encoded: [UInt8] = [UInt8(arc & 0x7F)]
            var value = arc >> 7
            while value > 0 {
                encoded.insert(UInt8((value & 0x7F) | 0x80), at: 0)
                value >>= 7
            }
            out.append(contentsOf: encoded)
        }
        return derTLV(0x06, out)
    }

    private static func derBitString(_ body: Data) -> Data {
        var content = Data([0x00])
        content.append(body)
        return derTLV(0x03, content)
    }

    private static func derUTCTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return derTLV(0x17, Data(formatter.string(from: date).utf8))
    }

    // MARK: - 编码、指纹与 v2 TLS 绑定双向认证

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ string: String) -> Data? {
        var normalized = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: normalized)
    }

    static func normalizePIN(_ raw: String) -> String {
        String(raw.filter { $0.isASCII && $0.isNumber })
    }

    static func userAgentFingerprint(_ raw: String?) -> String {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return ""
        }
        return String(hexEncode(SHA256.hash(data: Data(normalized.utf8))).prefix(16))
    }

    static func formatPairingCode(_ code: String) -> String {
        let digits = normalizePIN(code)
        guard digits.count == 6 else { return code }
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    static func deriveSessionKey(
        qrKey: Data,
        pin: String,
        token: String,
        certFingerprint: String
    ) -> SymmetricKey {
        var material = Data("PrismKit-PhoneShare-v2|".utf8)
        material.append(qrKey)
        material.append(Data("|".utf8))
        material.append(Data(normalizePIN(pin).utf8))
        material.append(Data("|".utf8))
        material.append(Data(token.utf8))
        material.append(Data("|".utf8))
        material.append(Data(certFingerprint.lowercased().utf8))
        let digest = SHA256.hash(data: material)
        return SymmetricKey(data: Data(digest))
    }

    static func clientAuthProof(
        sessionKey: SymmetricKey,
        challenge: String,
        clientNonce: String,
        token: String,
        certFingerprint: String
    ) -> String {
        let message = Data("c2s|\(challenge)|\(clientNonce)|\(token)|\(certFingerprint.lowercased())".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: sessionKey)
        return hexEncode(mac)
    }

    static func serverAuthProof(
        sessionKey: SymmetricKey,
        challenge: String,
        clientNonce: String,
        token: String,
        certFingerprint: String
    ) -> String {
        let message = Data("s2c|\(challenge)|\(clientNonce)|\(token)|\(certFingerprint.lowercased())".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: sessionKey)
        return hexEncode(mac)
    }

    static func pairingCode(
        sessionKey: SymmetricKey,
        challenge: String,
        clientNonce: String,
        certFingerprint: String
    ) -> String {
        let message = Data("sas|\(challenge)|\(clientNonce)|\(certFingerprint.lowercased())".utf8)
        let mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: sessionKey))
        let value = (UInt32(mac[0] & 0x7F) << 24)
            | (UInt32(mac[1]) << 16)
            | (UInt32(mac[2]) << 8)
            | UInt32(mac[3])
        return String(format: "%06u", value % 1_000_000)
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count {
            diff |= a[index] ^ b[index]
        }
        return diff == 0
    }

    // MARK: - 浏览器端精简 JS 双向认证模块（文件与文本走 TLS 原生流式传输）

    /// 与 Swift 端严格字节对齐的纯 JS 密钥派生、双向 HMAC 校验与 6 位 SAS 核验码计算。
    static let inlineJS: String = #"""
    function psUtf8Encode(str) {
      if (typeof TextEncoder !== 'undefined') {
        return new TextEncoder().encode(str);
      }
      var out = [];
      for (var i = 0; i < str.length; i++) {
        var code = str.charCodeAt(i);
        if (code < 0x80) {
          out.push(code);
        } else if (code < 0x800) {
          out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
        } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < str.length) {
          var next = str.charCodeAt(i + 1);
          if (next >= 0xdc00 && next <= 0xdfff) {
            var cp = 0x10000 + (((code - 0xd800) << 10) | (next - 0xdc00));
            out.push(
              0xf0 | (cp >> 18),
              0x80 | ((cp >> 12) & 0x3f),
              0x80 | ((cp >> 6) & 0x3f),
              0x80 | (cp & 0x3f)
            );
            i++;
          } else {
            out.push(0xef, 0xbf, 0xbd);
          }
        } else {
          out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
        }
      }
      return new Uint8Array(out);
    }

    function psBase64UrlDecode(str) {
      var clean = String(str || '').replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/=]/g, '');
      while (clean.length % 4 !== 0) clean += '=';
      var table = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      var bytes = [];
      for (var i = 0; i < clean.length; i += 4) {
        var c0 = table.indexOf(clean.charAt(i));
        var c1 = table.indexOf(clean.charAt(i + 1));
        var p2 = clean.charAt(i + 2);
        var p3 = clean.charAt(i + 3);
        var c2 = p2 === '=' ? 0 : table.indexOf(p2);
        var c3 = p3 === '=' ? 0 : table.indexOf(p3);
        if (c0 < 0 || c1 < 0 || (p2 !== '=' && c2 < 0) || (p3 !== '=' && c3 < 0)) {
          throw new Error('invalid_base64url');
        }
        var triple = (c0 << 18) | (c1 << 12) | (c2 << 6) | c3;
        bytes.push((triple >>> 16) & 0xff);
        if (p2 !== '=') bytes.push((triple >>> 8) & 0xff);
        if (p3 !== '=') bytes.push(triple & 0xff);
      }
      return new Uint8Array(bytes);
    }

    function psHexEncode(u8) {
      var hex = '';
      for (var i = 0; i < u8.length; i++) {
        var h = u8[i].toString(16);
        hex += (h.length === 1 ? '0' + h : h);
      }
      return hex;
    }

    function psRandomHex16() {
      var bytes = new Uint8Array(16);
      if (typeof crypto !== 'undefined' && crypto && crypto.getRandomValues) {
        crypto.getRandomValues(bytes);
      } else {
        var seed = (Date.now() ^ (typeof performance !== 'undefined' ? Math.floor(performance.now() * 1000) : 0)) >>> 0;
        for (var i = 0; i < bytes.length; i++) {
          seed = (seed * 1664525 + 1013904223) >>> 0;
          bytes[i] = ((seed >>> 24) ^ Math.floor(Math.random() * 256)) & 0xff;
        }
      }
      return psHexEncode(bytes);
    }

    function psConstantTimeEqual(a, b) {
      var sa = String(a || '');
      var sb = String(b || '');
      if (sa.length !== sb.length) return false;
      var diff = 0;
      for (var i = 0; i < sa.length; i++) {
        diff |= sa.charCodeAt(i) ^ sb.charCodeAt(i);
      }
      return diff === 0;
    }

    function psFormatPairingCode(code) {
      var digits = String(code || '').replace(/\D+/g, '');
      if (digits.length !== 6) return String(code || '');
      return digits.slice(0, 3) + ' ' + digits.slice(3, 6);
    }

    function psConcat() {
      var total = 0;
      for (var i = 0; i < arguments.length; i++) total += arguments[i].length;
      var out = new Uint8Array(total);
      var offset = 0;
      for (var j = 0; j < arguments.length; j++) {
        out.set(arguments[j], offset);
        offset += arguments[j].length;
      }
      return out;
    }

    var PS_SHA256_K = new Uint32Array([
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]);

    function psSha256(msg) {
      var bitLen = msg.length * 8;
      var padLen = ((msg.length + 9 + 63) >> 6) << 6;
      var padded = new Uint8Array(padLen);
      padded.set(msg, 0);
      padded[msg.length] = 0x80;
      var dv = new DataView(padded.buffer);
      dv.setUint32(padLen - 8, Math.floor(bitLen / 0x100000000), false);
      dv.setUint32(padLen - 4, bitLen >>> 0, false);

      var H = new Uint32Array([
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
      ]);
      var W = new Uint32Array(64);
      for (var off = 0; off < padLen; off += 64) {
        for (var i = 0; i < 16; i++) W[i] = dv.getUint32(off + i * 4, false);
        for (var j = 16; j < 64; j++) {
          var w15 = W[j - 15], w2 = W[j - 2];
          var s0 = ((w15 >>> 7) | (w15 << 25)) ^ ((w15 >>> 18) | (w15 << 14)) ^ (w15 >>> 3);
          var s1 = ((w2 >>> 17) | (w2 << 15)) ^ ((w2 >>> 19) | (w2 << 13)) ^ (w2 >>> 10);
          W[j] = (W[j - 16] + s0 + W[j - 7] + s1) >>> 0;
        }
        var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
        for (var r = 0; r < 64; r++) {
          var S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
          var ch = (e & f) ^ ((~e) & g);
          var t1 = (h + S1 + ch + PS_SHA256_K[r] + W[r]) >>> 0;
          var S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
          var maj = (a & b) ^ (a & c) ^ (b & c);
          var t2 = (S0 + maj) >>> 0;
          h = g; g = f; f = e; e = (d + t1) >>> 0;
          d = c; c = b; b = a; a = (t1 + t2) >>> 0;
        }
        H[0] = (H[0] + a) >>> 0; H[1] = (H[1] + b) >>> 0; H[2] = (H[2] + c) >>> 0; H[3] = (H[3] + d) >>> 0;
        H[4] = (H[4] + e) >>> 0; H[5] = (H[5] + f) >>> 0; H[6] = (H[6] + g) >>> 0; H[7] = (H[7] + h) >>> 0;
      }
      var out = new Uint8Array(32);
      var odv = new DataView(out.buffer);
      for (var k = 0; k < 8; k++) odv.setUint32(k * 4, H[k], false);
      return out;
    }

    function psHmacSha256(key, msg) {
      var k = key.length > 64 ? psSha256(key) : key;
      var kPad = new Uint8Array(64);
      kPad.set(k, 0);
      var iPad = new Uint8Array(64 + msg.length);
      var oPad = new Uint8Array(64 + 32);
      for (var i = 0; i < 64; i++) {
        iPad[i] = kPad[i] ^ 0x36;
        oPad[i] = kPad[i] ^ 0x5c;
      }
      iPad.set(msg, 64);
      oPad.set(psSha256(iPad), 64);
      return psSha256(oPad);
    }

    function psDeriveKey(qrKey, pinStr, tokenStr, certFingerprint) {
      var normPin = String(pinStr || '').replace(/\D+/g, '');
      var normFp = String(certFingerprint || '').toLowerCase();
      var prefix = psUtf8Encode('PrismKit-PhoneShare-v2|');
      var bar = psUtf8Encode('|');
      return psSha256(psConcat(
        prefix,
        qrKey,
        bar,
        psUtf8Encode(normPin),
        bar,
        psUtf8Encode(tokenStr),
        bar,
        psUtf8Encode(normFp)
      ));
    }

    function psClientAuthProof(sessionKey, challengeStr, clientNonceStr, tokenStr, certFingerprint) {
      var msg = psUtf8Encode('c2s|' + challengeStr + '|' + clientNonceStr + '|' + tokenStr + '|' + String(certFingerprint || '').toLowerCase());
      return psHexEncode(psHmacSha256(sessionKey, msg));
    }

    function psServerAuthProof(sessionKey, challengeStr, clientNonceStr, tokenStr, certFingerprint) {
      var msg = psUtf8Encode('s2c|' + challengeStr + '|' + clientNonceStr + '|' + tokenStr + '|' + String(certFingerprint || '').toLowerCase());
      return psHexEncode(psHmacSha256(sessionKey, msg));
    }

    function psPairingCode(sessionKey, challengeStr, clientNonceStr, certFingerprint) {
      var msg = psUtf8Encode('sas|' + challengeStr + '|' + clientNonceStr + '|' + String(certFingerprint || '').toLowerCase());
      var mac = psHmacSha256(sessionKey, msg);
      var value = (((mac[0] & 0x7f) << 24) | (mac[1] << 16) | (mac[2] << 8) | mac[3]) >>> 0;
      var code = String(value % 1000000);
      while (code.length < 6) code = '0' + code;
      return code;
    }
    """#
}
