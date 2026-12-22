package mextensionserver.impl

import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.source.model.SManga

/*
 * Lays a details result over the entry the host already knows, as Mihon's and Aniyomi's
 * apps do.
 *
 * A source's details call returns an update, not a whole entry: legacy parsers
 * `SManga.create()` / `SAnime.create()` a fresh object and fill only the metadata they
 * found, never the `url` (the entry's identity; `url` is `lateinit`, so reading it off such
 * an update throws, BUG-1767). So identity always comes from the receiver; every metadata
 * field takes the update's value when the update set one and keeps the known value
 * otherwise. That covers the source-private `memo` (tachiyomix 1.6, Aniyomi lib 17) and
 * every non-wire field too: a merge that copies only the wire fields silently drops what
 * the source stored for its next call (BUG-6270).
 *
 * One rule for both hosts: the desktop sidecar (`MihonInvoker`) and the Android host
 * (`MihonChannelHandler`; `prepareAniyomiSourceApi` copies this one file into the app).
 */

/** Manga details merge; see the file comment. */
fun SManga.mergedWithDetails(update: SManga): SManga =
    copy().also { merged ->
        lateinitOrNull { update.title }?.takeIf(String::isNotEmpty)?.let { merged.title = it }
        update.thumbnail_url?.let { merged.thumbnail_url = it }
        update.banner?.let { merged.banner = it }
        update.artist?.let { merged.artist = it }
        update.author?.let { merged.author = it }
        update.description?.let { merged.description = it }
        if (update.status != SManga.UNKNOWN) merged.status = update.status
        update.genres.takeIf(List<String>::isNotEmpty)?.let { merged.genres = it }
        update.altTitles.takeIf(List<String>::isNotEmpty)?.let { merged.altTitles = it }
        update.language?.let { merged.language = it }
        update.originalLanguage?.let { merged.originalLanguage = it }
        update.contentRating?.let { merged.contentRating = it }
        update.rating?.let { merged.rating = it }
        update.externalLinks.takeIf(List<SManga.ExternalLink>::isNotEmpty)?.let { merged.externalLinks = it }
        update.extraInfo.takeIf(List<SManga.ExtraInfo>::isNotEmpty)?.let { merged.extraInfo = it }
        if (update.trackers.isNotEmpty()) merged.trackers = merged.trackers + update.trackers
        if (update.stats != SManga.Stats()) merged.stats = update.stats
        update.readingMode?.let { merged.readingMode = it }
        merged.update_strategy = update.update_strategy
        if (update.memo.isNotEmpty()) merged.memo = update.memo
        merged.initialized = update.initialized || merged.initialized
    }

/**
 * Anime details merge; see the file comment. `update_strategy` and `fetch_type` always
 * come from the update, as in Aniyomi's `SAnime.copyFrom` (a details parse decides
 * whether the entry expands into episodes or seasons); `season_number` only when the
 * update set one (the lib-16 default is -1).
 */
fun SAnime.mergedWithDetails(update: SAnime): SAnime {
    val base = this
    return SAnime.create().also { merged ->
        merged.url = base.url
        merged.title = lateinitOrNull { update.title }?.takeIf(String::isNotEmpty) ?: base.title
        merged.thumbnail_url = update.thumbnail_url ?: base.thumbnail_url
        merged.background_url = update.background_url ?: base.background_url
        merged.artist = update.artist ?: base.artist
        merged.author = update.author ?: base.author
        merged.description = update.description ?: base.description
        merged.genre = update.genre ?: base.genre
        merged.status = if (update.status != SAnime.UNKNOWN) update.status else base.status
        merged.update_strategy = update.update_strategy
        merged.fetch_type = update.fetch_type
        merged.season_number = if (update.season_number >= 0) update.season_number else base.season_number
        merged.memo = if (update.memo.isNotEmpty()) update.memo else base.memo
        merged.initialized = update.initialized || base.initialized
    }
}

/**
 * Reads a `lateinit` property a third-party source may have left unset. Only the
 * not-assigned signal is caught; every other exception still propagates.
 */
private inline fun <T> lateinitOrNull(read: () -> T): T? =
    try {
        read()
    } catch (_: UninitializedPropertyAccessException) {
        null
    }
