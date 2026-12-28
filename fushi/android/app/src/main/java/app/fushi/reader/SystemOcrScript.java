package app.fushi.reader;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.Locale;

/**
 * Android 系统 OCR（ML Kit）的文字模型脚本分类。
 *
 * <p>纯函数、不碰任何 Android 运行时 API，可在 JVM 单测（{@code SystemOcrScriptTest}）里直接覆盖；
 * {@link SystemOcrChannel} 的识别器缓存（{@code EnumMap}）与选项选择都以这里为唯一真相源，不会分叉。
 *
 * <p>按 BCP-47 主子标签（以及显式 {@code Deva} 文字子标签）匹配，避免前缀碰撞把非天城文 / 非中日韩
 * 的三字母语言（如 {@code mri} 毛利语、{@code hil} 希利盖农语、{@code sag} 桑戈语）误路由到错误模型。
 */
enum SystemOcrScript {
    JA("ja"),
    ZH("zh"),
    KO("ko"),
    DEVA("deva"),
    LATN("latn");

    final String key;

    SystemOcrScript(@NonNull String key) {
        this.key = key;
    }

    @NonNull
    static SystemOcrScript forLanguage(@Nullable String language) {
        if (language == null) {
            return LATN;
        }
        final String trimmed = language.trim().toLowerCase(Locale.ROOT);
        if (trimmed.isEmpty()) {
            return LATN;
        }
        final String[] subtags = trimmed.split("[-_]");
        if (subtags.length == 0 || subtags[0].isEmpty()) {
            return LATN;
        }
        // Check explicit ISO 15924 4-letter script subtags first so tags like
        // "hi-Latn" or "ja-Latn" route to LATIN rather than Devanagari/Japanese.
        for (int i = 1; i < subtags.length; i++) {
            final String subtag = subtags[i];
            if (subtag.length() != 4) {
                continue;
            }
            switch (subtag) {
                case "deva":
                    return DEVA;
                case "latn":
                    return LATN;
                case "jpan":
                case "hira":
                case "kana":
                    return JA;
                case "hans":
                case "hant":
                case "hani":
                    return ZH;
                case "kore":
                case "hang":
                    return KO;
                default:
                    break;
            }
        }
        final String primary = subtags[0];
        switch (primary) {
            case "ja":
                return JA;
            case "zh":
                return ZH;
            case "ko":
                return KO;
            case "hi":
            case "mr":
            case "ne":
            case "sa":
                return DEVA;
            default:
                return LATN;
        }
    }

    @NonNull
    static String scriptKeyFor(@Nullable String language) {
        return forLanguage(language).key;
    }
}
