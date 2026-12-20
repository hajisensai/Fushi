package eu.kanade.tachiyomi.source.model

/**
 * Fushi host ABI: the tachiyomix 1.6 value form and the tachiyomix 1.7 callback form
 * of the combined update result (Mihon's `source-api`, mihonapp/mihon@2e4a8e036c,
 * Apache-2.0).
 *
 * 1.7 made [manga] / [chapters] / [related] suspend callbacks so a source can defer
 * the work until the app asks for it. 1.6 extensions still link the value
 * constructor `(SManga, List)` and the `getManga()` / `getChapters()` getters that
 * return the values; those stay as hidden members. Host code always reads through
 * the callbacks, which both forms fill.
 */
@Suppress("UNUSED")
class SMangaUpdate(
    val manga: suspend () -> SManga,
    val chapters: suspend () -> List<SChapter>,
    val related: (suspend () -> List<SManga>)? = null,
) {
    private var legacyManga: SManga? = null
    private var legacyChapters: List<SChapter>? = null

    constructor(
        manga: SManga,
        chapters: List<SChapter>,
        related: List<SManga>? = null,
    ) : this({ manga }, { chapters }, related?.let { list -> suspend { list } }) {
        legacyManga = manga
        legacyChapters = chapters
    }

    constructor(
        manga: SManga,
        chapters: suspend () -> List<SChapter>,
        related: (suspend () -> List<SManga>)? = null,
    ) : this({ manga }, chapters, related)

    @Deprecated("Use the constructor with related instead", level = DeprecationLevel.HIDDEN)
    constructor(manga: SManga, chapters: List<SChapter>) : this(manga, chapters, null)

    @Deprecated("Use the suspend API instead", level = DeprecationLevel.HIDDEN)
    @JvmName("getManga")
    fun getMangaLegacy(): SManga = legacyManga ?: error(LEGACY_ONLY)

    @Deprecated("Use the suspend API instead", level = DeprecationLevel.HIDDEN)
    @JvmName("getChapters")
    fun getChaptersLegacy(): List<SChapter> = legacyChapters ?: error(LEGACY_ONLY)

    private companion object {
        const val LEGACY_ONLY = "Only available for an SMangaUpdate made with values, as before tachiyomix 1.7"
    }
}
