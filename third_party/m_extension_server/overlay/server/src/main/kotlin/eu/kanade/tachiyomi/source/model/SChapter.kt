@file:Suppress("ktlint:standard:property-naming")
@file:OptIn(ExperimentalTime::class)

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import java.io.Serializable
import kotlin.time.ExperimentalTime
import kotlin.time.Instant

/**
 * Fushi host ABI: the union of extensions-lib 1.4 / tachiyomix 1.6 and tachiyomix 1.7
 * (members and nested types as Mihon's `source-api`, mihonapp/mihon@2e4a8e036c,
 * Apache-2.0). See [SManga] for why the host must carry every 1.7 member.
 *
 * [chapter_number] is a view of [number] and [scanlator] a view of [scanlators]
 * (Mihon's semantics), so either generation of extension reads back what it wrote.
 */
interface SChapter : Serializable {
    var url: String

    var name: String

    /** @since tachiyomix 1.7 */
    var thumbnail: Thumbnail?

    /** @since tachiyomix 1.7 */
    var volume: String?

    @Deprecated("Provide SChapter.number instead")
    var chapter_number: Float

    /** @since tachiyomix 1.7 */
    var number: String?

    @Deprecated("Provide SChapter.scanlators instead")
    var scanlator: String?

    /** @since tachiyomix 1.7 */
    var scanlators: List<String>

    var date_upload: Long

    /** @since tachiyomix 1.7 */
    var language: String?

    /** @since tachiyomix 1.7 */
    var contentAccess: ContentAccess

    /** @since tachiyomix 1.7 */
    var note: String?

    /** @since tachiyomix 1.7 */
    var stats: Stats

    /** @since tachiyomix 1.7 */
    var hasMusic: Boolean

    var memo: JsonObject

    @Suppress("DEPRECATION")
    fun copyFrom(other: SChapter) {
        name = other.name
        url = other.url
        date_upload = other.date_upload
        volume = other.volume
        number = other.number
        scanlators = other.scanlators
        language = other.language
        contentAccess = other.contentAccess
        note = other.note
        stats = other.stats
        hasMusic = other.hasMusic
        thumbnail = other.thumbnail
        runCatching { other.memo }.getOrNull()?.let { memo = it }
    }

    /** @since tachiyomix 1.7 */
    class Thumbnail(
        val url: String,
        val aspectRatio: Double = 1.0,
    )

    /** @since tachiyomix 1.7 */
    data class Stats(
        val views: Long? = null,
        val likes: Long? = null,
    )

    /** @since tachiyomix 1.7 */
    sealed interface ContentAccess {
        data object Open : ContentAccess

        data object Unlocked : ContentAccess

        data object Locked : ContentAccess

        data class Scheduled(
            val unlockAt: Instant,
        ) : ContentAccess
    }

    companion object {
        fun create(): SChapter = SChapterImpl()
    }
}
