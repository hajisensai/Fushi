package eu.kanade.tachiyomi

import eu.kanade.tachiyomi.source.model.SManga
import mextensionserver.impl.HostReaderImageFormats

/**
 * Used by extensions.
 *
 * Fushi host ABI: every member Mihon's app declares (mihonapp/mihon@2e4a8e036c,
 * `app/.../AppInfo.kt`, Apache-2.0). Extensions link these by descriptor; a member the host
 * lacks is a `NoSuchMethodError` the moment an extension asks for it. The Android host
 * declares the same members (`fushi/android/.../eu/kanade/tachiyomi/AppInfo.kt`).
 *
 * @since extension-lib 1.3
 */
object AppInfo {
    fun getVersionCode() = BuildConfig.VERSION_CODE

    fun getVersionName() = BuildConfig.VERSION_NAME

    /**
     * Page formats the manga reader can display.
     *
     * @since extension-lib 1.5
     */
    fun getSupportedImageMimeTypes(): List<String> = HostReaderImageFormats.mimeTypes

    /**
     * Highest [SManga.ContentRating] the user allows. Fushi has no content-rating
     * preference, so every rating is allowed (what extensions saw before tachiyomix 1.7).
     *
     * @since tachiyomix 1.7
     */
    fun getMaxContentRating(): SManga.ContentRating = SManga.ContentRating.Adults
}
