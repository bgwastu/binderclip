import Foundation

/// Offline tracking-parameter and redirect cleaner ported from bgwastu/cleancopy (MIT rules only).
enum LinkCleaner {
    private struct Provider {
        let pattern: NSRegularExpression
        let rules: [NSRegularExpression]
        let keepParams: Set<String>
        let resetQueryPaths: [NSRegularExpression]
        let canonicalPaths: [(NSRegularExpression, String)]
    }

    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>\[\]{}\"]+"#, options: .caseInsensitive)
    private static let trailingPunct = CharacterSet(charactersIn: ".,;:!?")

    private static let globalRules: [NSRegularExpression] = [
        #"^utm_.*"#, #"^fbclid$"#, #"^gclid$"#, #"^gclsrc$"#, #"^dclid$"#, #"^msclkid$"#,
        #"^mc_cid$"#, #"^mc_eid$"#, #"^_ga$"#, #"^_gl$"#, #"^yclid$"#, #"^twclid$"#,
        #"^ttclid$"#, #"^zanpid$"#, #"^_hsenc$"#, #"^_hsmi$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    private static func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static let shopeeDomains = #"shopee\.(?:co\.id|com\.my|sg|ph|vn|co\.th|tw|com\.br|com\.mx|com\.co|cl)"#
    private static let tokopediaProductPath =
        #"^/(?!(?:search|discovery|promo|campaign|blog|help|about|p|product|shop|find|topads|play|stream|plus|bebas-ongkir|cek-ongkir|mitra|finance|seller|login|register|cart|checkout|order|invoice|notifications|inbox|settings|wishlist|official-store|mall|l)(?:/|$))[^/]+/[^/]+/?$"#

    private static let providers: [Provider] = [
        Provider(
            pattern: rx(#"^https?://(?:[a-z0-9-]+\.)*facebook\.com/"#),
            rules: ["rdid", "share_url", "mibextid", "sfnsn", "paipv", "eav", "extid"].map { rx("^\($0)$") },
            keepParams: [], resetQueryPaths: [], canonicalPaths: []
        ),
        Provider(
            pattern: rx("^https?://(?:[a-z0-9-]+\\.)*\(shopeeDomains)(?:[/:?#]|$)"),
            rules: ["af_.*", "is_retargeting", "deep_and_deferred", "d_id", "pid", "c", "v4", "__mobile__",
                    "is_from_login", "is_from_app", "share_?id", "share_channel_code", "smtt", "mmp_pid",
                    "uls_trackid", "gads_t_sig", "exp_group", "stm_source", "stm_medium", "promotionId", "publish_id"].map { rx("^\($0)$") },
            keepParams: [],
            resetQueryPaths: [rx(#"^/product/\d+/\d+/?$"#), rx(#"^/[^/]+-i\.\d+\.\d+/?$"#)],
            canonicalPaths: [
                (rx(#"^/(?:universal-link/)?opaanlp/(\d+)/(\d+)(?:/.*)?$"#), "/product/$1/$2"),
                (rx(#"^/universal-link/product/(\d+)/(\d+)(?:/.*)?$"#), "/product/$1/$2"),
            ]
        ),
        Provider(
            pattern: rx(#"^https?://(?:[a-z0-9-]+\.)*tokopedia\.com(?:[/:?#]|$)"#),
            rules: ["src", "trkid", "whid", "extParam", "_branch_match_id", "_branch_referrer",
                    "t_id", "t_st", "t_pp", "t_efo", "t_ef", "t_sm", "t_spt"].map { rx("^\($0)$") },
            keepParams: [],
            resetQueryPaths: [rx(tokopediaProductPath)],
            canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:(?:[a-z0-9-]+\.)*google(?:\.[a-z]{2,})+/maps|maps\.google(?:\.[a-z]{2,})+|maps\.app\.goo\.gl|goo\.gl/maps)(?:[/:?#]|$)"#),
            rules: ["g_ep", "g_st", "coh", "entry", "sca_esv", "skid"].map { rx("^\($0)$") },
            keepParams: [], resetQueryPaths: [], canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:www\.)?google(?:\.[a-z]{2,})+/search(?:[?#]|$)"#),
            rules: ["shndl", "shem", "kgs", "shmd"].map { rx("^\($0)$") },
            keepParams: [], resetQueryPaths: [], canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:(?:www|mobile)\.)?(?:x|twitter)\.com(?:[/:?#]|$)"#),
            rules: ["s", "t", "a", "si", "cn", "ref_src", "ref_url", "src", "cxt", "mx"].map { rx("^\($0)$") },
            keepParams: [],
            resetQueryPaths: [rx(#"^/[^/]+/status/\d+(?:/(?:photo|video)/\d+)?/?$"#), rx(#"^/i/(?:web/)?status/\d+/?$"#)],
            canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:[a-z0-9-]+\.)*?tiktok\.com"#),
            rules: ["is_from_webapp", "is_copy_url", "sender_device", "sender_web_id", "web_id", "share_.*",
                    "sharer_language", "social_share_type", "tt_from", "u_code", "preview_pb", "_d", "_t", "_r",
                    "checksum", "sec_uid", "sec_user_id", "iid", "ugbiz_name", "enter_from", "enter_method",
                    "refer", "embed_source", "link_reflow_popup_iteration_sharer", "timestamp", "user_id", "source"].map { rx("^\($0)$") },
            keepParams: [],
            resetQueryPaths: [rx(#"^/@[^/]+/(?:video|photo)/\d+/?$"#), rx(#"^/v/\d+(?:\.html)?/?$"#)],
            canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:[a-z0-9-]+\.)*?instagram\.com"#),
            rules: ["igsh", "igshid", "ig_rid", "ig_mid"].map { rx("^\($0)$") },
            keepParams: ["img_index"],
            resetQueryPaths: [rx(#"^/(?:[^/]+/)?(?:p|reel|reels|tv)/[^/]+/?$"#), rx(#"^/stories/[^/]+/\d+/?$"#)],
            canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:www\.)?threads\.(?:com|net)(?:[/:?#]|$)"#),
            rules: ["xmt", "slof", "igsh", "igshid"].map { rx("^\($0)$") },
            keepParams: [],
            resetQueryPaths: [rx(#"^/@[^/]+/post/[^/]+(?:/media)?/?$"#)],
            canonicalPaths: []
        ),
        Provider(
            pattern: rx(#"^https?://(?:[a-z0-9-]+\.)*?(?:youtube\.com|youtu\.be)"#),
            rules: ["si", "is", "ab_channel", "ab_channel_id", "embeds_referring_euri",
                    "embeds_referring_origin", "source_ve_path", "widget_referrer"].map { rx("^\($0)$") },
            keepParams: [], resetQueryPaths: [], canonicalPaths: []
        ),
    ]

    static func cleanText(_ text: String) -> String {
        let full = NSRange(text.startIndex..., in: text)
        let matches = urlRegex.matches(in: text, range: full)
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: result) else { continue }
            let raw = String(result[swiftRange])
            let trimmed = trimTrailing(raw)
            let suffix = String(raw.dropFirst(trimmed.count))
            let cleaned = cleanURL(trimmed)
            if cleaned != trimmed {
                result.replaceSubrange(swiftRange, with: cleaned + suffix)
            }
        }
        return result
    }

    static func cleanURL(_ raw: String) -> String {
        guard var current = unwrapYouTubeRedirect(raw),
              var components = URLComponents(string: current) else { return raw }
        let matched = providers.filter { matches($0.pattern, current) }
        if !matched.isEmpty {
            var path = components.path
            for provider in matched {
                for (regex, template) in provider.canonicalPaths where matches(regex, path) {
                    let r = NSRange(path.startIndex..., in: path)
                    path = regex.stringByReplacingMatches(in: path, range: r, withTemplate: template)
                }
            }
            components.path = path
            let shouldReset = matched.contains { p in p.resetQueryPaths.contains { matches($0, path) } }
            let keep = matched.reduce(into: Set<String>()) { $0.formUnion($1.keepParams) }
            if let items = components.queryItems, !items.isEmpty {
                if shouldReset {
                    let kept = items.filter { keep.contains($0.name.lowercased()) }
                    components.queryItems = kept.isEmpty ? nil : kept
                } else {
                    let rules = globalRules + matched.flatMap(\.rules)
                    let kept = items.filter { item in
                        let lower = item.name.lowercased()
                        if keep.contains(lower) { return true }
                        return !rules.contains { matches($0, item.name) }
                    }
                    components.queryItems = kept.isEmpty ? nil : kept
                }
            }
        } else if let items = components.queryItems, !items.isEmpty {
            let kept = items.filter { item in !globalRules.contains { matches($0, item.name) } }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        current = components.string ?? raw
        return current
    }

    private static func unwrapYouTubeRedirect(_ raw: String) -> String? {
        guard let comps = URLComponents(string: raw),
              let host = comps.host?.lowercased(), host.hasSuffix("youtube.com"),
              comps.path == "/attribution_link",
              let u = comps.queryItems?.first(where: { $0.name == "u" })?.value else {
            return raw
        }
        let target = u.hasPrefix("/") ? "https://www.youtube.com" + u : u
        return target.lowercased().hasPrefix("http") ? target : raw
    }

    private static func trimTrailing(_ raw: String) -> String {
        var value = raw
        while let scalar = value.unicodeScalars.last, trailingPunct.contains(scalar) {
            value.removeLast()
        }
        while value.hasSuffix(")"), value.filter({ $0 == ")" }).count > value.filter({ $0 == "(" }).count {
            value.removeLast()
            while let scalar = value.unicodeScalars.last, trailingPunct.contains(scalar) {
                value.removeLast()
            }
        }
        return value
    }

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}
