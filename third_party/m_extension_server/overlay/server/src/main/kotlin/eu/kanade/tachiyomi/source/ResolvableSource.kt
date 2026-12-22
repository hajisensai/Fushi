package eu.kanade.tachiyomi.source

import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga

/**
 * A source that can open a url of its site as an entry (and chapter).
 *
 * Fushi host ABI (tachiyomix 1.7, as Mihon's `source-api` at mihonapp/mihon@2e4a8e036c,
 * Apache-2.0). An extension class that implements an interface the host lacks fails to
 * load at all, so the host declares it even though Fushi does not resolve urls yet.
 *
 * @since tachiyomix 1.7
 */
interface ResolvableSource {
    /** Whether [url] belongs to this source and [resolve] can open it. */
    fun isResolvable(url: String): Boolean

    /** The entry (and chapter, when the url points at one) behind [url]. */
    suspend fun resolve(url: String): Resource

    sealed interface Resource {
        class Manga(
            val manga: SManga,
            val chapter: SChapter? = null,
        ) : Resource
    }
}
