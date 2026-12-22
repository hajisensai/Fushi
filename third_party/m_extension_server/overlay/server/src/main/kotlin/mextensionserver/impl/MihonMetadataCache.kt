package mextensionserver.impl

import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga

/**
 * Retains what the bridge's wire format does not carry across its stateless RPCs.
 *
 * The host sends a manga / chapter back to the bridge as its wire fields only
 * (`MangaData` / `ChapterData`: url, title, genre, chapter_number, scanlator, ...). Mihon
 * hands a source back the whole entry it stored, so sources rely on everything else they
 * set: the tachiyomix 1.6 `memo`, and since tachiyomix 1.7 the alt titles, banner,
 * languages, content rating, rating, links, extra info, trackers, stats, reading mode,
 * update strategy, and on chapters the thumbnail, volume, number, language, access,
 * note, stats and music flag (BUG-6270). This cache keeps a snapshot of the last entry a
 * source returned per url and lays those fields back onto the rebuilt one.
 *
 * The 1.7 lists that the wire carries only joined ([SManga.genres] as `genre`,
 * [SChapter.scanlators] as `scanlator`) and the 1.7 [SChapter.number] that the wire
 * carries only as the float `chapter_number` come back from the snapshot when the wire
 * value still matches it, so a genre containing ", " or a chapter "12a" survives the trip;
 * when the host sends a different value, the host's value wins.
 *
 * Anime entries get the same treatment: the anime wire (`AnimeData` / `EpisodeData`) has
 * no slot for the Aniyomi lib 16 `background_url`, `fetch_type`, `season_number`,
 * `fillermark`, `summary`, `preview_url` or the lib 17 `memo`, so without the snapshot a
 * source got them back blank on its next call (the Android host keeps whole objects and
 * never had this gap).
 */
internal object MihonMetadataCache {
    private const val MAX_ENTRIES = 8192

    private enum class Kind {
        MANGA,
        CHAPTER,
        ANIME,
        EPISODE,
    }

    /** [source] is a manga [Source] or an [AnimeSource]; matched by identity. */
    private class Key(
        val source: Any,
        val kind: Kind,
        val url: String,
    ) {
        override fun equals(other: Any?): Boolean =
            other is Key &&
                other.source === source &&
                other.kind == kind &&
                other.url == url

        override fun hashCode(): Int {
            var result = System.identityHashCode(source)
            result = 31 * result + kind.hashCode()
            result = 31 * result + url.hashCode()
            return result
        }
    }

    private val lock = Any()
    private val entries = LinkedHashMap<Key, Any>(16, 0.75f, true)

    fun remember(
        source: Source,
        manga: SManga,
    ) {
        val url = runCatching { manga.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = runCatching { manga.copy() }.getOrNull() ?: return
        remember(Key(source, Kind.MANGA, url), snapshot)
    }

    fun remember(
        source: Source,
        chapter: SChapter,
    ) {
        val url = runCatching { chapter.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = runCatching { SChapter.create().also { it.copyFrom(chapter) } }.getOrNull() ?: return
        remember(Key(source, Kind.CHAPTER, url), snapshot)
    }

    fun remember(
        source: AnimeSource,
        anime: SAnime,
    ) {
        val url = runCatching { anime.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot =
            SAnime.create().also { copy ->
                copy.url = url
                copy.background_url = anime.background_url
                copy.update_strategy = anime.update_strategy
                copy.fetch_type = anime.fetch_type
                copy.season_number = anime.season_number
                copy.memo = anime.memo
            }
        remember(Key(source, Kind.ANIME, url), snapshot)
    }

    fun remember(
        source: AnimeSource,
        episode: SEpisode,
    ) {
        val url = runCatching { episode.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot =
            SEpisode.create().also { copy ->
                copy.url = url
                copy.fillermark = episode.fillermark
                copy.summary = episode.summary
                copy.preview_url = episode.preview_url
                copy.memo = episode.memo
            }
        remember(Key(source, Kind.EPISODE, url), snapshot)
    }

    @Suppress("DEPRECATION")
    fun restore(
        source: Source,
        manga: SManga,
    ) {
        val url = runCatching { manga.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = restore(Key(source, Kind.MANGA, url)) as? SManga ?: return
        runCatching {
            manga.memo = snapshot.memo
            manga.altTitles = snapshot.altTitles
            manga.banner = snapshot.banner
            manga.language = snapshot.language
            manga.originalLanguage = snapshot.originalLanguage
            manga.contentRating = snapshot.contentRating
            manga.rating = snapshot.rating
            manga.externalLinks = snapshot.externalLinks
            manga.extraInfo = snapshot.extraInfo
            manga.trackers = snapshot.trackers
            manga.stats = snapshot.stats
            manga.readingMode = snapshot.readingMode
            manga.update_strategy = snapshot.update_strategy
            if (manga.genre == snapshot.genre) manga.genres = snapshot.genres
        }
    }

    @Suppress("DEPRECATION")
    fun restore(
        source: Source,
        chapter: SChapter,
    ) {
        val url = runCatching { chapter.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = restore(Key(source, Kind.CHAPTER, url)) as? SChapter ?: return
        runCatching {
            chapter.memo = snapshot.memo
            chapter.thumbnail = snapshot.thumbnail
            chapter.volume = snapshot.volume
            chapter.language = snapshot.language
            chapter.contentAccess = snapshot.contentAccess
            chapter.note = snapshot.note
            chapter.stats = snapshot.stats
            chapter.hasMusic = snapshot.hasMusic
            if (chapter.chapter_number == snapshot.chapter_number) chapter.number = snapshot.number
            if (chapter.scanlator == snapshot.scanlator) chapter.scanlators = snapshot.scanlators
        }
    }

    fun restore(
        source: AnimeSource,
        anime: SAnime,
    ) {
        val url = runCatching { anime.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = restore(Key(source, Kind.ANIME, url)) as? SAnime ?: return
        anime.background_url = snapshot.background_url
        anime.update_strategy = snapshot.update_strategy
        anime.fetch_type = snapshot.fetch_type
        anime.season_number = snapshot.season_number
        anime.memo = snapshot.memo
    }

    fun restore(
        source: AnimeSource,
        episode: SEpisode,
    ) {
        val url = runCatching { episode.url }.getOrNull()?.takeIf(String::isNotBlank) ?: return
        val snapshot = restore(Key(source, Kind.EPISODE, url)) as? SEpisode ?: return
        episode.fillermark = snapshot.fillermark
        episode.summary = snapshot.summary
        episode.preview_url = snapshot.preview_url
        episode.memo = snapshot.memo
    }

    /**
     * Drops every entry of [source] (a manga [Source] or an [AnimeSource]).
     *
     * Clearing a source's data does not come here: `/source-data/clear` never loads the
     * extension (BUG-5713), and the host retires this process right after it
     * (`DesktopMihonRuntime.clearSourceData`), which takes every snapshot with it.
     */
    fun remove(source: Any) {
        synchronized(lock) {
            entries.keys.removeAll { it.source === source }
        }
    }

    fun clear() {
        synchronized(lock) {
            entries.clear()
        }
    }

    private fun remember(
        key: Key,
        snapshot: Any,
    ) {
        synchronized(lock) {
            entries[key] = snapshot
            while (entries.size > MAX_ENTRIES) {
                entries.entries.iterator().run {
                    next()
                    remove()
                }
            }
        }
    }

    private fun restore(key: Key): Any? =
        synchronized(lock) {
            entries[key]
        }
}
