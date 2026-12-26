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
                break;
        }
        for (int i = 1; i < subtags.length; i++) {
            if ("deva".equals(subtags[i])) {
                return DEVA;
            }
        }
        return LATN;
    }

    @NonNull
    static String scriptKeyFor(@Nullable String language) {
        return forLanguage(language).key;
    }
}
