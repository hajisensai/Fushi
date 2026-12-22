package eu.kanade.tachiyomi.source.model

import android.net.Uri
import eu.kanade.tachiyomi.network.ProgressListener
import rx.subjects.Subject

/**
 * Fushi host ABI: the union of the extensions-lib 1.4 / tachiyomix 1.6 page and the
 * tachiyomix 1.7 one (Mihon's `source-api`, mihonapp/mihon@2e4a8e036c, Apache-2.0).
 *
 * 1.7 builds pages as `Page(url, imageUrl, musicKey)` without an index: the app
 * orders pages by their position in the list. [index] is only there for pages made
 * with the legacy index constructors and throws otherwise, exactly as on Mihon, so
 * host code must key pages by list position, never by [index].
 *
 * The status / progress plumbing below is host-only (upstream M-Extension-Server)
 * and unchanged.
 */
open class Page(
    val url: String = "",
    var imageUrl: String? = null,
    /** @since tachiyomix 1.7 */
    var musicKey: String? = null,
) : ProgressListener {
    private var legacyIndex: Int? = null

    @Deprecated("Not used by the app")
    open val index: Int
        get() = legacyIndex ?: error(LEGACY_ONLY)

    @Deprecated("Not used by sources")
    @Transient
    var uri: Uri? = null

    /** @since tachiyomix 1.7 */
    constructor(index: Int, url: String, imageUrl: String?, musicKey: String?) : this(url, imageUrl, musicKey) {
        legacyIndex = index
    }

    @Suppress("DEPRECATION")
    @Deprecated("The app doesn't utilize the index and uri fields", ReplaceWith("Page(url, imageUrl)"))
    constructor(
        index: Int,
        url: String = "",
        imageUrl: String? = null,
        uri: Uri? = null,
    ) : this(url, imageUrl) {
        legacyIndex = index
        this.uri = uri
    }

    @Suppress("DEPRECATION")
    val number: Int
        get() = index + 1

    @Transient
    @Volatile
    var status: Int = 0
        set(value) {
            field = value
            statusSubject?.onNext(value)
            statusCallback?.invoke(this)
        }

    @Transient
    @Volatile
    var progress: Int = 0
        set(value) {
            field = value
            statusCallback?.invoke(this)
        }

    @Transient
    private var statusSubject: Subject<Int, Int>? = null

    @Transient
    private var statusCallback: ((Page) -> Unit)? = null

    override fun update(
        bytesRead: Long,
        contentLength: Long,
        done: Boolean,
    ) {
        progress =
            if (contentLength > 0) {
                (100 * bytesRead / contentLength).toInt()
            } else {
                -1
            }
    }

    fun setStatusSubject(subject: Subject<Int, Int>?) {
        this.statusSubject = subject
    }

    fun setStatusCallback(f: ((Page) -> Unit)?) {
        statusCallback = f
    }

    companion object {
        const val QUEUE = 0
        const val LOAD_PAGE = 1
        const val DOWNLOAD_IMAGE = 2
        const val READY = 3
        const val ERROR = 4

        private const val LEGACY_ONLY = "Only available for a Page made with an index, as before tachiyomix 1.7"
    }
}
