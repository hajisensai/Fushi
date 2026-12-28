package app.fushi.reader

import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * Android ML Kit 系统 OCR 语言标签 → 文字模型脚本枚举（[SystemOcrScript]）。
 *
 * 缓存键（`EnumMap`）与识别器选项共用同一份枚举，保证「按脚本复用模型」与「按脚本挑模型」不会分叉；
 * 同时按 BCP-47 主子标签（及显式 `Deva` 文字子标签）匹配，避免前缀碰撞把非天城文 / 非中日韩
 * 的三字母语言（如 `mri` 毛利语、`hil` 希利盖农语、`sag` 桑戈语）误路由到错误模型。
 */
class SystemOcrScriptTest {
    @Test
    fun devanagariLanguagesRouteToDevaScript() {
        for (tag in listOf(
            "hi",
            "hi-IN",
            "hi_IN",
            "HI-Deva",
            "  hi-IN  ",
            "mr",
            "mr-IN",
            "ne",
            "ne-NP",
            "sa",
            "sa-IN",
            "ks-Deva",
            "sd_deva_IN",
        )) {
            assertEquals(
                SystemOcrScript.DEVA,
                SystemOcrScript.forLanguage(tag),
                "expected '$tag' to route to Devanagari ML Kit model",
            )
            assertEquals("deva", SystemOcrScript.scriptKeyFor(tag), "key for '$tag'")
        }
    }

    @Test
    fun existingCjkScriptsRemainStable() {
        for ((tag, expected) in listOf(
            "ja" to SystemOcrScript.JA,
            "ja-JP" to SystemOcrScript.JA,
            "JA_jp" to SystemOcrScript.JA,
            "zh" to SystemOcrScript.ZH,
            "zh-Hans" to SystemOcrScript.ZH,
            "zh-Hant-TW" to SystemOcrScript.ZH,
            "zh_CN" to SystemOcrScript.ZH,
            "ko" to SystemOcrScript.KO,
            "ko-KR" to SystemOcrScript.KO,
        )) {
            assertEquals(expected, SystemOcrScript.forLanguage(tag), "tag='$tag'")
            assertEquals(expected.key, SystemOcrScript.scriptKeyFor(tag), "key for '$tag'")
        }
    }

    @Test
    fun latinUnknownMalformedAndPrefixCollisionTagsFallBackToLatin() {
        for (tag in listOf(
            null,
            "",
            "   ",
            "-",
            "_",
            "---",
            "-deva",
            "_deva",
            "en",
            "en-US",
            "fr-FR",
            // ISO 639-2 三字母码与双字母主标签同前缀，但不是天城文 / 中日韩。
            "mri", // Māori (Latin), shares "mr" prefix
            "hil", // Hiligaynon (Latin), shares "hi" prefix
            "sag", // Sango (Latin), shares "sa" prefix
            "jav", // Javanese, shares "ja" prefix
            "kon", // Kongo (Latin), shares "ko" prefix
            "nds", // Low German (Latin)
            "ks-Arab",
            // Explicit Latn script subtag overrides Devanagari/CJK primary language.
            "hi-Latn",
            "hi-Latn-IN",
            "hi_latn",
            "ja-Latn",
            "zh-Latn-pinyin",
            "ko-Latn",
        )) {
            assertEquals(
                SystemOcrScript.LATN,
                SystemOcrScript.forLanguage(tag),
                "expected '$tag' to fall back to Latin ML Kit model",
            )
            assertEquals("latn", SystemOcrScript.scriptKeyFor(tag), "key for '$tag'")
        }
    }
}
