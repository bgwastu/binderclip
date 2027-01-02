package net.wastu.binderclip

import android.content.ClipDescription
import android.os.Build

/** Detects OS-sensitive clipboard flags and high-confidence secrets without logging content. */
internal object ClipboardSecretGuard {
    const val AUTO_CLEAR_DELAY_MS = 30_000L

    private val secretPatterns = listOf(
        Regex("-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"),
        Regex("\\bAKIA[0-9A-Z]{16}\\b"),
        Regex("\\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})\\b"),
        Regex("\\bsk-[A-Za-z0-9_-]{20,}\\b"),
        Regex("\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b"),
        Regex("\\bAIza[0-9A-Za-z_-]{35}\\b"),
        Regex("\\beyJ[A-Za-z0-9_-]{10,}\\.eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\b"),
    )

    private val cardCandidate = Regex("(?<!\\d)(?:\\d[ -]?){13,19}(?!\\d)")

    fun isSensitiveClip(description: ClipDescription?): Boolean {
        if (description == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        return description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true
    }

    fun containsSecret(text: String): Boolean {
        if (secretPatterns.any { it.containsMatchIn(text) }) return true
        return cardCandidate.findAll(text).any { match ->
            val digits = match.value.filter { it in '0'..'9' }
            digits.length in 13..19 && passesLuhn(digits)
        }
    }

    fun passesLuhn(digits: String): Boolean {
        var sum = 0
        var doubleDigit = false
        for (i in digits.length - 1 downTo 0) {
            val value = digits[i] - '0'
            if (value !in 0..9) return false
            sum += if (doubleDigit) {
                val doubled = value * 2
                if (doubled > 9) doubled - 9 else doubled
            } else {
                value
            }
            doubleDigit = !doubleDigit
        }
        return sum > 0 && sum % 10 == 0
    }
}
