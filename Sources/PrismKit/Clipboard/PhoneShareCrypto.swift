// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import Security

/// 扫码互传的端到端加密与质询认证原语（ChaCha20-Poly1305 + URL `#k` 密钥 + 6 位安全码）。
enum PhoneShareCrypto {
    static let chunkSize = 1_048_576
    static let maxFailedPinAttempts = 5

    // MARK: - 随机密钥与安全码生成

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

    static func makeSessionID() -> String {
        makeRandomHex(byteCount: 16)
    }

    static func makeUploadID() -> String {
        makeRandomHex(byteCount: 16)
    }

    private static func makeRandomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 编码与密钥派生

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

    static func deriveSessionKey(qrKey: Data, pin: String, token: String) -> SymmetricKey {
        var material = Data("PrismKit-PhoneShare-v1|".utf8)
        material.append(qrKey)
        material.append(Data("|".utf8))
        material.append(Data(normalizePIN(pin).utf8))
        material.append(Data("|".utf8))
        material.append(Data(token.utf8))
        let digest = SHA256.hash(data: material)
        return SymmetricKey(data: Data(digest))
    }

    static func authProof(sessionKey: SymmetricKey, challenge: String, token: String) -> String {
        let message = Data("auth|\(challenge)|\(token)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: sessionKey)
        return mac.map { String(format: "%02x", $0) }.joined()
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

    // MARK: - ChaCha20-Poly1305 AEAD 与 AAD

    static func seal(_ plaintext: Data, key: SymmetricKey, aad: String, nonce: Data? = nil) throws -> Data {
        let chachaNonce: ChaChaPoly.Nonce
        if let nonce {
            chachaNonce = try ChaChaPoly.Nonce(data: nonce)
        } else {
            chachaNonce = ChaChaPoly.Nonce()
        }
        let sealed = try ChaChaPoly.seal(
            plaintext,
            using: key,
            nonce: chachaNonce,
            authenticating: Data(aad.utf8)
        )
        return sealed.combined
    }

    static func open(_ combined: Data, key: SymmetricKey, aad: String) throws -> Data {
        let sealed = try ChaChaPoly.SealedBox(combined: combined)
        return try ChaChaPoly.open(sealed, using: key, authenticating: Data(aad.utf8))
    }

    static func aadMeta(token: String, sessionID: String) -> String {
        "ps1|meta|\(token)|\(sessionID)"
    }

    static func aadDownloadChunk(token: String, sessionID: String, index: Int, isFinal: Bool) -> String {
        "ps1|dl|\(token)|\(sessionID)|\(index)|\(isFinal ? 1 : 0)"
    }

    static func aadItems(token: String, sessionID: String) -> String {
        "ps1|items|\(token)|\(sessionID)"
    }

    static func aadItemChunk(token: String, sessionID: String, itemID: String, index: Int, isFinal: Bool) -> String {
        "ps1|item-dl|\(token)|\(sessionID)|\(itemID)|\(index)|\(isFinal ? 1 : 0)"
    }

    static func aadUploadText(token: String, sessionID: String) -> String {
        "ps1|up-text|\(token)|\(sessionID)"
    }

    static func aadUploadInit(token: String, sessionID: String) -> String {
        "ps1|up-init|\(token)|\(sessionID)"
    }

    static func aadUploadChunk(token: String, sessionID: String, uploadID: String, index: Int, isFinal: Bool) -> String {
        "ps1|up-chunk|\(token)|\(sessionID)|\(uploadID)|\(index)|\(isFinal ? 1 : 0)"
    }

    // MARK: - 浏览器端纯 JS 密码学实现（不依赖 HTTPS WebCrypto）

    /// 与 Swift 端严格字节对齐的纯 JS 密码学模块，在局域网明文 HTTP 网页下即可完成端到端加密。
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

    function psUtf8Decode(u8) {
      if (typeof TextDecoder !== 'undefined') {
        return new TextDecoder('utf-8', { fatal: false }).decode(u8);
      }
      var out = '';
      var i = 0;
      while (i < u8.length) {
        var b0 = u8[i++];
        if (b0 < 0x80) {
          out += String.fromCharCode(b0);
        } else if ((b0 & 0xe0) === 0xc0 && i < u8.length) {
          var b1 = u8[i++];
          out += String.fromCharCode(((b0 & 0x1f) << 6) | (b1 & 0x3f));
        } else if ((b0 & 0xf0) === 0xe0 && i + 1 < u8.length) {
          var c1 = u8[i++], c2 = u8[i++];
          out += String.fromCharCode(((b0 & 0x0f) << 12) | ((c1 & 0x3f) << 6) | (c2 & 0x3f));
        } else if ((b0 & 0xf8) === 0xf0 && i + 2 < u8.length) {
          var d1 = u8[i++], d2 = u8[i++], d3 = u8[i++];
          var cp = (((b0 & 0x07) << 18) | ((d1 & 0x3f) << 12) | ((d2 & 0x3f) << 6) | (d3 & 0x3f)) - 0x10000;
          out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
        } else {
          out += '\ufffd';
        }
      }
      return out;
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

    function psDeriveKey(qrKey, pinStr, tokenStr) {
      var normPin = String(pinStr || '').replace(/\D+/g, '');
      var prefix = psUtf8Encode('PrismKit-PhoneShare-v1|');
      var bar = psUtf8Encode('|');
      return psSha256(psConcat(prefix, qrKey, bar, psUtf8Encode(normPin), bar, psUtf8Encode(tokenStr)));
    }

    function psAuthProof(sessionKey, challengeStr, tokenStr) {
      var msg = psUtf8Encode('auth|' + challengeStr + '|' + tokenStr);
      return psHexEncode(psHmacSha256(sessionKey, msg));
    }

    function psChaCha20Block(key, counter, nonce) {
      var st = new Uint32Array(16);
      st[0] = 0x61707865; st[1] = 0x3320646e; st[2] = 0x79622d32; st[3] = 0x6b206574;
      var kdv = new DataView(key.buffer, key.byteOffset, key.byteLength);
      for (var i = 0; i < 8; i++) st[4 + i] = kdv.getUint32(i * 4, true);
      st[12] = counter >>> 0;
      var ndv = new DataView(nonce.buffer, nonce.byteOffset, nonce.byteLength);
      for (var j = 0; j < 3; j++) st[13 + j] = ndv.getUint32(j * 4, true);

      var w = new Uint32Array(st);
      function qr(a, b, c, d) {
        w[a] = (w[a] + w[b]) >>> 0; w[d] ^= w[a]; w[d] = ((w[d] << 16) | (w[d] >>> 16)) >>> 0;
        w[c] = (w[c] + w[d]) >>> 0; w[b] ^= w[c]; w[b] = ((w[b] << 12) | (w[b] >>> 20)) >>> 0;
        w[a] = (w[a] + w[b]) >>> 0; w[d] ^= w[a]; w[d] = ((w[d] << 8) | (w[d] >>> 24)) >>> 0;
        w[c] = (w[c] + w[d]) >>> 0; w[b] ^= w[c]; w[b] = ((w[b] << 7) | (w[b] >>> 25)) >>> 0;
      }
      for (var round = 0; round < 10; round++) {
        qr(0, 4, 8, 12); qr(1, 5, 9, 13); qr(2, 6, 10, 14); qr(3, 7, 11, 15);
        qr(0, 5, 10, 15); qr(1, 6, 11, 12); qr(2, 7, 8, 13); qr(3, 4, 9, 14);
      }
      var out = new Uint8Array(64);
      var odv = new DataView(out.buffer);
      for (var x = 0; x < 16; x++) odv.setUint32(x * 4, (w[x] + st[x]) >>> 0, true);
      return out;
    }

    function psChaCha20Xor(key, startCounter, nonce, input) {
      var out = new Uint8Array(input.length);
      var ctr = startCounter >>> 0;
      for (var off = 0; off < input.length; off += 64) {
        var blk = psChaCha20Block(key, ctr, nonce);
        ctr = (ctr + 1) >>> 0;
        var end = Math.min(64, input.length - off);
        for (var i = 0; i < end; i++) out[off + i] = input[off + i] ^ blk[i];
      }
      return out;
    }

    function psLeBytesToBigInt(bytes, start, len) {
      var v = 0n;
      for (var i = len - 1; i >= 0; i--) {
        v = (v << 8n) | BigInt(bytes[start + i]);
      }
      return v;
    }

    function psPoly1305(otk32, msg) {
      var rBytes = new Uint8Array(16);
      rBytes.set(otk32.subarray(0, 16), 0);
      rBytes[3] &= 15; rBytes[7] &= 15; rBytes[11] &= 15; rBytes[15] &= 15;
      rBytes[4] &= 252; rBytes[8] &= 252; rBytes[12] &= 252;
      var r = psLeBytesToBigInt(rBytes, 0, 16);
      var s = psLeBytesToBigInt(otk32, 16, 16);
      var p = (1n << 130n) - 5n;
      var acc = 0n;
      for (var off = 0; off < msg.length; off += 16) {
        var take = Math.min(16, msg.length - off);
        var n = psLeBytesToBigInt(msg, off, take) | (1n << BigInt(take * 8));
        acc = ((acc + n) * r) % p;
      }
      var res = acc + s;
      var tag = new Uint8Array(16);
      for (var i = 0; i < 16; i++) {
        tag[i] = Number((res >> BigInt(i * 8)) & 0xffn);
      }
      return tag;
    }

    function psBuildPolyData(aad, ct) {
      var aadPad = (16 - (aad.length % 16)) % 16;
      var ctPad = (16 - (ct.length % 16)) % 16;
      var total = aad.length + aadPad + ct.length + ctPad + 16;
      var buf = new Uint8Array(total);
      buf.set(aad, 0);
      buf.set(ct, aad.length + aadPad);
      var dv = new DataView(buf.buffer);
      var lenOff = aad.length + aadPad + ct.length + ctPad;
      dv.setUint32(lenOff, aad.length >>> 0, true);
      dv.setUint32(lenOff + 4, Math.floor(aad.length / 0x100000000), true);
      dv.setUint32(lenOff + 8, ct.length >>> 0, true);
      dv.setUint32(lenOff + 12, Math.floor(ct.length / 0x100000000), true);
      return buf;
    }

    function psAeadSeal(key, nonce12, plain, aad) {
      var otk = psChaCha20Block(key, 0, nonce12).subarray(0, 32);
      var ct = psChaCha20Xor(key, 1, nonce12, plain);
      var macData = psBuildPolyData(aad, ct);
      var tag = psPoly1305(otk, macData);
      return psConcat(nonce12, ct, tag);
    }

    function psAeadOpen(key, combined, aad) {
      if (!combined || combined.length < 28) throw new Error('truncated');
      var nonce12 = combined.subarray(0, 12);
      var ct = combined.subarray(12, combined.length - 16);
      var tag = combined.subarray(combined.length - 16);
      var otk = psChaCha20Block(key, 0, nonce12).subarray(0, 32);
      var macData = psBuildPolyData(aad, ct);
      var expected = psPoly1305(otk, macData);
      var diff = 0;
      for (var i = 0; i < 16; i++) diff |= tag[i] ^ expected[i];
      if (diff !== 0) throw new Error('auth_failed');
      return psChaCha20Xor(key, 1, nonce12, ct);
    }

    function psRandomNonce12() {
      var out = new Uint8Array(12);
      if (typeof crypto !== 'undefined' && crypto && crypto.getRandomValues) {
        crypto.getRandomValues(out);
        return out;
      }
      throw new Error('no_csprng');
    }
    """#
}
