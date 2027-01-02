package net.wastu.binderclip

import java.net.URI
import java.net.URLDecoder
import java.util.regex.Pattern

/** Offline tracking-parameter and redirect cleaner ported from bgwastu/cleancopy (MIT rules only). */
internal object LinkCleaner {
    private data class Provider(
        val pattern: Regex,
        val rules: List<Regex>,
        val keepParams: Set<String> = emptySet(),
        val resetQueryPaths: List<Regex> = emptyList(),
        val canonicalPaths: List<Pair<Regex, String>> = emptyList(),
    )

    private val urlPattern = Pattern.compile("https?://[^\\s<>\\[\\]{}\\\"]+", Pattern.CASE_INSENSITIVE)
    private const val TRAILING_PUNCT = ".,;:!?"

    private fun rx(pattern: String) = Regex(pattern, RegexOption.IGNORE_CASE)

    private val globalRules = listOf(
        "utm_.*", "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "mc_cid", "mc_eid",
        "_ga", "_gl", "yclid", "twclid", "ttclid", "zanpid", "_hsenc", "_hsmi",
    ).map { rx("^$it$") }

    private const val SHOPEE_DOMAINS = "shopee\\.(?:co\\.id|com\\.my|sg|ph|vn|co\\.th|tw|com\\.br|com\\.mx|com\\.co|cl)"
    private const val TOKOPEDIA_PRODUCT_PATH =
        "^/(?!(?:search|discovery|promo|campaign|blog|help|about|p|product|shop|find|topads|" +
            "play|stream|plus|bebas-ongkir|cek-ongkir|mitra|finance|seller|login|register|cart|" +
            "checkout|order|invoice|notifications|inbox|settings|wishlist|official-store|mall|l)" +
            "(?:/|\$))[^/]+/[^/]+/?\$"

    private val providers = listOf(
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*facebook\\.com/"),
            rules = listOf("rdid", "share_url", "mibextid", "sfnsn", "paipv", "eav", "extid").map { rx("^$it$") },
        ),
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*$SHOPEE_DOMAINS(?:[/:?#]|\$)"),
            rules = listOf(
                "af_.*", "is_retargeting", "deep_and_deferred", "d_id", "pid", "c", "v4",
                "__mobile__", "is_from_login", "is_from_app", "share_?id", "share_channel_code",
                "smtt", "mmp_pid", "uls_trackid", "gads_t_sig", "exp_group", "stm_source",
                "stm_medium", "promotionId", "publish_id",
            ).map { rx("^$it$") },
            resetQueryPaths = listOf(rx("^/product/\\d+/\\d+/?\$"), rx("^/[^/]+-i\\.\\d+\\.\\d+/?\$")),
            canonicalPaths = listOf(
                rx("^/(?:universal-link/)?opaanlp/(\\d+)/(\\d+)(?:/.*)?\$") to "/product/$1/$2",
                rx("^/universal-link/product/(\\d+)/(\\d+)(?:/.*)?\$") to "/product/$1/$2",
            ),
        ),
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*tokopedia\\.com(?:[/:?#]|\$)"),
            rules = listOf(
                "src", "trkid", "whid", "extParam", "_branch_match_id", "_branch_referrer",
                "t_id", "t_st", "t_pp", "t_efo", "t_ef", "t_sm", "t_spt",
            ).map { rx("^$it$") },
            resetQueryPaths = listOf(rx(TOKOPEDIA_PRODUCT_PATH)),
        ),
        Provider(
            pattern = rx("^https?://(?:(?:[a-z0-9-]+\\.)*google(?:\\.[a-z]{2,})+/maps|maps\\.google(?:\\.[a-z]{2,})+|maps\\.app\\.goo\\.gl|goo\\.gl/maps)(?:[/:?#]|\$)"),
            rules = listOf("g_ep", "g_st", "coh", "entry", "sca_esv", "skid").map { rx("^$it$") },
        ),
        Provider(
            pattern = rx("^https?://(?:www\\.)?google(?:\\.[a-z]{2,})+/search(?:[?#]|\$)"),
            rules = listOf("shndl", "shem", "kgs", "shmd").map { rx("^$it$") },
        ),
        Provider(
            pattern = rx("^https?://(?:(?:www|mobile)\\.)?(?:x|twitter)\\.com(?:[/:?#]|\$)"),
            rules = listOf("s", "t", "a", "si", "cn", "ref_src", "ref_url", "src", "cxt", "mx").map { rx("^$it$") },
            resetQueryPaths = listOf(
                rx("^/[^/]+/status/\\d+(?:/(?:photo|video)/\\d+)?/?\$"),
                rx("^/i/(?:web/)?status/\\d+/?\$"),
            ),
        ),
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*?tiktok\\.com"),
            rules = listOf(
                "is_from_webapp", "is_copy_url", "sender_device", "sender_web_id", "web_id",
                "share_.*", "sharer_language", "social_share_type", "tt_from", "u_code", "preview_pb",
                "_d", "_t", "_r", "checksum", "sec_uid", "sec_user_id", "iid", "ugbiz_name",
                "enter_from", "enter_method", "refer", "embed_source", "link_reflow_popup_iteration_sharer",
                "timestamp", "user_id", "source",
            ).map { rx("^$it$") },
            resetQueryPaths = listOf(rx("^/@[^/]+/(?:video|photo)/\\d+/?\$"), rx("^/v/\\d+(?:\\.html)?/?\$")),
        ),
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*?instagram\\.com"),
            rules = listOf("igsh", "igshid", "ig_rid", "ig_mid").map { rx("^$it$") },
            keepParams = setOf("img_index"),
            resetQueryPaths = listOf(
                rx("^/(?:[^/]+/)?(?:p|reel|reels|tv)/[^/]+/?\$"),
                rx("^/stories/[^/]+/\\d+/?\$"),
            ),
        ),
        Provider(
            pattern = rx("^https?://(?:www\\.)?threads\\.(?:com|net)(?:[/:?#]|\$)"),
            rules = listOf("xmt", "slof", "igsh", "igshid").map { rx("^$it$") },
            resetQueryPaths = listOf(rx("^/@[^/]+/post/[^/]+(?:/media)?/?\$")),
        ),
        Provider(
            pattern = rx("^https?://(?:[a-z0-9-]+\\.)*?(?:youtube\\.com|youtu\\.be)"),
            rules = listOf(
                "si", "is", "ab_channel", "ab_channel_id",
                "embeds_referring_euri", "embeds_referring_origin", "source_ve_path", "widget_referrer",
            ).map { rx("^$it$") },
        ),
    )

    fun cleanText(text: String): String {
        val matcher = urlPattern.matcher(text)
        val out = StringBuffer()
        var changed = false
        while (matcher.find()) {
            val raw = matcher.group()
            val trimmed = trimTrailing(raw)
            val suffix = raw.substring(trimmed.length)
            val cleaned = cleanUrl(trimmed)
            if (cleaned != trimmed) changed = true
            matcher.appendReplacement(out, java.util.regex.Matcher.quoteReplacement(cleaned + suffix))
        }
        if (!changed) return text
        matcher.appendTail(out)
        return out.toString()
    }

    fun cleanUrl(raw: String): String {
        val current = unwrapYouTubeRedirect(raw)
        val uri = runCatching { URI(current) }.getOrNull() ?: return raw
        val matched = providers.filter { it.pattern.containsMatchIn(current) }
        var path = uri.rawPath.orEmpty()
        for (provider in matched) {
            for ((regex, replacement) in provider.canonicalPaths) {
                if (regex.containsMatchIn(path)) path = regex.replace(path, replacement)
            }
        }
        val query = uri.rawQuery
        val nextQuery = if (query.isNullOrEmpty()) {
            query
        } else {
            val shouldReset = matched.any { p -> p.resetQueryPaths.any { it.containsMatchIn(path) } }
            val keep = matched.flatMapTo(HashSet()) { it.keepParams }
            val rules = globalRules + matched.flatMap { it.rules }
            val kept = query.split('&').filter { pair ->
                val name = runCatching { URLDecoder.decode(pair.substringBefore('='), "UTF-8") }.getOrDefault(pair.substringBefore('='))
                val lower = name.lowercase()
                if (lower in keep) true
                else if (shouldReset) false
                else rules.none { it.matches(name) }
            }
            kept.takeIf { it.isNotEmpty() }?.joinToString("&")
        }
        return runCatching {
            URI(uri.scheme, uri.rawAuthority, path.ifEmpty { null }, nextQuery, uri.rawFragment).toASCIIString()
        }.getOrDefault(raw)
    }

    private fun unwrapYouTubeRedirect(raw: String): String {
        val uri = runCatching { URI(raw) }.getOrNull() ?: return raw
        val host = uri.host?.lowercase() ?: return raw
        if (!host.endsWith("youtube.com") || uri.rawPath != "/attribution_link") return raw
        val uParam = uri.rawQuery?.split('&')?.firstOrNull { it.startsWith("u=") }?.substringAfter("u=") ?: return raw
        val decoded = runCatching { URLDecoder.decode(uParam, "UTF-8") }.getOrNull() ?: return raw
        val target = if (decoded.startsWith("/")) "https://www.youtube.com$decoded" else decoded
        return if (target.startsWith("http://", true) || target.startsWith("https://", true)) target else raw
    }

    private fun trimTrailing(raw: String): String {
        var value = raw.trimEnd { it in TRAILING_PUNCT }
        while (value.endsWith(')') && value.count { it == ')' } > value.count { it == '(' }) {
            value = value.dropLast(1).trimEnd { it in TRAILING_PUNCT }
        }
        return value
    }
}
