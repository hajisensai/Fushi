package mextensionserver.impl

import eu.kanade.tachiyomi.source.model.SManga

/**
 * Lays a details result over the entry the host already knows, as Mihon's app does.
 *
 * A source's details call returns an update, not a whole entry: legacy parsers
 * `SManga.create()` a fresh object and fill only the metadata they found, never the `url`
 * (the entry's identity; `url` is `lateinit`, so reading it off such an update throws,
 * BUG-1767). So identity always comes from [this]; every metadata field takes the update's
 * value when the update set one and keeps the known value otherwise. That covers the
 * tachiyomix 1.6 `memo` and every tachiyomix 1.7 field too: a merge that copies only the
 * wire fields silently drops what the source stored for its next call (BUG-6270).
 *
 * One rule for both hosts: the desktop sidecar (`MihonInvoker`) and the Android host
 * (`MihonChannelHandler`; `prepareAniyomiSourceApi` copies this one file into the app).
 */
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
 * Reads a `lateinit` property a third-party source may have left unset. Only the
 * not-assigned signal is caught; every other exception still propagates.
 */
private inline fun <T> lateinitOrNull(read: () -> T): T? =
    try {
        read()
    } catch (_: UninitializedPropertyAccessException) {
        null
    }
