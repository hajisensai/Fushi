@file:Suppress("ktlint:standard:property-naming")

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import java.io.Serializable

/**
 * Fushi host ABI: the union of extensions-lib 1.4 / tachiyomix 1.6 and tachiyomix 1.7.
 *
 * The 1.7 members and nested types follow Mihon's `source-api` at
 * mihonapp/mihon@2e4a8e036c (Apache-2.0), which is the host the 1.7 extensions
 * (keiyoushi since 2026-12-15) are written for. A dex links by descriptor: an
 * extension that sets [contentRating] or builds a [ContentRating] dies with
 * `NoClassDefFoundError` / `NoSuchMethodError` on a host without them, even when
 * its own code checks support first (BUG-6270). `MangaExtensionAbiTest` pins every
 * member real APKs link against.
 *
 * [genre] is a view of [genres] (Mihon's semantics), so a 1.7 extension that only
 * fills [genres] and a pre-1.7 one that only fills [genre] read back the same way.
 */
interface SManga : Serializable {
    var url: String

    var title: String

    /** @since tachiyomix 1.7 */
    var altTitles: List<String>

    var thumbnail_url: String?

    /** @since tachiyomix 1.7 */
    var banner: String?

    var artist: String?

    var author: String?

    var status: Int

    /** BCP 47 language of this entry. @since tachiyomix 1.7 */
    var language: String?

    /** @since tachiyomix 1.7 */
    var originalLanguage: String?

    /** @since tachiyomix 1.7 */
    var contentRating: ContentRating?

    /** @since tachiyomix 1.7 */
    var rating: Rating?

    var description: String?

    @Deprecated("Provide SManga.genres instead")
    var genre: String?

    /** @since tachiyomix 1.7 */
    var genres: List<String>

    /** @since tachiyomix 1.7 */
    var externalLinks: List<ExternalLink>

    /** @since tachiyomix 1.7 */
    var extraInfo: List<ExtraInfo>

    /** @since tachiyomix 1.7 */
    var trackers: Map<Tracker, String>

    /** @since tachiyomix 1.7 */
    var stats: Stats

    /** @since tachiyomix 1.7 */
    var readingMode: ReadingMode?

    var update_strategy: UpdateStrategy

    /**
     * Source-specific metadata introduced by TachiyomiX 1.6.
     */
    var memo: JsonObject

    var initialized: Boolean

    @Suppress("DEPRECATION")
    fun copyFrom(other: SManga) {
        if (other.author != null) {
            author = other.author
        }

        if (other.artist != null) {
            artist = other.artist
        }

        if (other.description != null) {
            description = other.description
        }

        if (other.genre != null) {
            genre = other.genre
        }

        if (other.thumbnail_url != null) {
            thumbnail_url = other.thumbnail_url
        }

        status = other.status
        runCatching { other.memo }.getOrNull()?.let { memo = it }

        if (!initialized) {
            initialized = other.initialized
        }
    }

    /** Every field, as Mihon's `SManga.copy()`. @since tachiyomix 1.7 */
    fun copy(): SManga =
        create().also {
            it.url = url
            it.title = title
            it.altTitles = altTitles
            it.artist = artist
            it.author = author
            it.description = description
            it.genres = genres
            it.status = status
            it.thumbnail_url = thumbnail_url
            it.banner = banner
            it.language = language
            it.originalLanguage = originalLanguage
            it.contentRating = contentRating
            it.rating = rating
            it.externalLinks = externalLinks
            it.extraInfo = extraInfo
            it.trackers = trackers
            it.stats = stats
            it.readingMode = readingMode
            it.update_strategy = update_strategy
            it.initialized = initialized
            it.memo = memo
        }

    /** @since tachiyomix 1.7 */
    class Rating(
        val score: Int,
        val votes: Int? = null,
    )

    /** @since tachiyomix 1.7 */
    class ExternalLink(
        val label: String,
        val url: String,
        val language: String? = null,
    )

    /** @since tachiyomix 1.7 */
    class ExtraInfo(
        val label: String,
        val value: String,
    )

    /** @since tachiyomix 1.7 */
    enum class Tracker {
        AniList,
        Bangumi,
        Comick,
        Hikka,
        Kitsu,
        MangaBaka,
        MangaUpdates,
        MyAnimeList,
        Shikimori,
        AnimePlanet,
        NovelUpdates,
    }

    /** @since tachiyomix 1.7 */
    data class Stats(
        val views: Long? = null,
        val likes: Long? = null,
        val followers: Long? = null,
    )

    /** @since tachiyomix 1.7 */
    enum class ContentRating {
        Everyone,
        Teen,
        Mature,
        Adults,
    }

    /** @since tachiyomix 1.7 */
    enum class ReadingMode {
        RightToLeft,
        LeftToRight,
        LongStrip,
    }

    companion object {
        const val UNKNOWN = 0
        const val ONGOING = 1
        const val COMPLETED = 2
        const val LICENSED = 3
        const val PUBLISHING_FINISHED = 4
        const val CANCELLED = 5
        const val ON_HIATUS = 6

        /** @since tachiyomix 1.7 */
        const val DROPPED = 7

        /** @since tachiyomix 1.7 */
        const val UPCOMING = 8

        fun create(): SManga = SMangaImpl()
    }
}
