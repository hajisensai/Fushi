package eu.kanade.tachiyomi

import eu.kanade.tachiyomi.source.model.SManga
import mextensionserver.impl.HostReaderImageFormats

import app.fushi.reader.BuildConfig

/**
 * Host API that Mihon extensions link against (extension-lib 1.3+, image MIME
 * types since 1.5). Upstream Mihon declares it in its **app** module, not in
 * `source-api`, so `prepareMihonSourceApi` never brings it in; the Android host
 * has to declare it itself (BUG-4738). Extensions compile it `compileOnly` and
 * resolve `AppInfo.INSTANCE.getVersionName()` etc. by name at runtime, so the
 * shape must stay a Kotlin `object` with instance methods of exactly these
 * signatures, and R8 must keep it (proguard-rules.pro, Mihon host ABI block).
 *
 * Version values differ between forks; extensions only use them for
 * User-Agent strings.
 */
object AppInfo {
    fun getVersionCode(): Int = BuildConfig.VERSION_CODE

    fun getVersionName(): String = BuildConfig.VERSION_NAME

    /**
     * Page formats the manga reader can display (extensions-lib 1.5). One list for the
     * desktop sidecar and this host: `mextensionserver.impl.HostReaderImageFormats`,
     * copied in by `prepareAniyomiSourceApi`.
     */
    fun getSupportedImageMimeTypes(): List<String> = HostReaderImageFormats.mimeTypes

    /**
     * Highest [SManga.ContentRating] the user allows (tachiyomix 1.7). Fushi has no
     * content-rating preference, so every rating is allowed (what extensions saw before
     * 1.7). Same answer as the desktop sidecar's `AppInfo`.
     */
    fun getMaxContentRating(): SManga.ContentRating = SManga.ContentRating.Adults
}
