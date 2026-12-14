// SPDX-License-Identifier: MIT

import Foundation

/// 清理剪贴板 HTTP/HTTPS 链接中的常见追踪参数（utm_*、spm、fbclid、vd_source 等）。
/// 采用保守名单，避免误删签名下载链接、OAuth 回调或业务查询参数。
enum ClipboardURLCleaner {
    private static let exactTrackingKeys: Set<String> = [
        // 通用广告与统计
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "yclid", "msclkid",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok",
        "vero_id", "oly_enc_id", "oly_anon_id", "rb_clickid", "s_cid",
        "igshid", "igsh", "si", "ref_src", "ref_url",
        "tracking_id", "track_id", "clickid",
        // 国内常见平台分享追踪参数
        "spm", "spm_id_from", "from_spmid", "vd_source", "from_source",
        "share_source", "share_medium", "share_plat", "share_session_id",
        "share_tag", "share_times", "share_from", "buvid", "bbid",
        "xhs_share_id", "xsec_source", "ali_trackid", "pvid", "scm",
        "tt_from", "u_code", "is_story_h5",
    ]

    private static let trackingPrefixes: [String] = [
        "utm_",
    ]

    /// 若输入是单条 HTTP/HTTPS 链接且包含可移除的追踪参数，返回净化后的链接；否则返回 nil。
    static func cleanIfTrackingURL(_ rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let items = components.queryItems, !items.isEmpty
        else { return nil }

        let kept = items.filter { !isTrackingParameter($0.name) }
        guard kept.count < items.count else { return nil }

        components.queryItems = kept.isEmpty ? nil : kept
        guard let cleaned = components.string, cleaned != trimmed else { return nil }
        return cleaned
    }

    static func isTrackingParameter(_ name: String) -> Bool {
        let lower = name.lowercased()
        if exactTrackingKeys.contains(lower) { return true }
        return trackingPrefixes.contains { lower.hasPrefix($0) }
    }
}
