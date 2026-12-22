package mextensionserver.impl

import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import mextensionserver.model.AnimeData
import mextensionserver.model.ChapterData
import mextensionserver.model.EpisodeData
import mextensionserver.model.MangaData

/*
 * The one way the sidecar turns a wire entry the host sent back into the source's model.
 *
 * The wire carries only a few fields, so each converter lays back what
 * [MihonMetadataCache] kept from the entry the source returned before (memo and every
 * other non-wire field, BUG-6270). Every request path must build entries here: a second
 * converter elsewhere hands the source a blank memo again (the video path once had its
 * own copy).
 */

internal fun MangaData.toSManga(source: Source): SManga =
    SManga.create().also { manga ->
        manga.url = url ?: ""
        manga.title = title ?: ""
        manga.artist = artist
        manga.author = author
        manga.description = description
        manga.genre = genre
        manga.status = status ?: 0
        manga.thumbnail_url = thumbnail_url
        manga.initialized = initialized ?: false
        MihonMetadataCache.restore(source, manga)
    }

internal fun ChapterData.toSChapter(source: Source): SChapter =
    SChapter.create().also { chapter ->
        chapter.url = url ?: ""
        chapter.name = name ?: ""
        chapter.date_upload = date_upload ?: 0L
        chapter.chapter_number = chapter_number ?: 0f
        chapter.scanlator = scanlator
        MihonMetadataCache.restore(source, chapter)
    }

internal fun AnimeData.toSAnime(source: AnimeSource): SAnime =
    SAnime.create().also { anime ->
        anime.url = url ?: ""
        anime.title = title ?: ""
        anime.artist = artist
        anime.author = author
        anime.description = description
        anime.genre = genre
        anime.status = status ?: 0
        anime.thumbnail_url = thumbnail_url
        anime.initialized = initialized ?: false
        MihonMetadataCache.restore(source, anime)
    }

internal fun EpisodeData.toSEpisode(source: AnimeSource): SEpisode =
    SEpisode.create().also { episode ->
        episode.url = url ?: ""
        episode.name = name ?: ""
        episode.date_upload = date_upload ?: 0L
        episode.episode_number = episode_number ?: 0f
        episode.scanlator = scanlator
        MihonMetadataCache.restore(source, episode)
    }
