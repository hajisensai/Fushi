package mextensionserver.impl

import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.UpdateStrategy
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The details merge both hosts share (HostMangaDetailsMerge.kt, BUG-6270 / BUG-1767). */
class HostMangaDetailsMergeTest {
    @Test
    fun `identity comes from the known entry, metadata from the update`() {
        val known = entry()
        val update = SManga.create() // a legacy parser's fresh object: url never set
        update.description = "New description"
        update.status = SManga.COMPLETED

        val merged = known.mergedWithDetails(update)

        assertEquals("/manga/1", merged.url)
        assertEquals("Known title", merged.title)
        assertEquals("New description", merged.description)
        assertEquals(SManga.COMPLETED, merged.status)
        assertEquals("Known author", merged.author)
    }

    @Test
    fun `memo and tachiyomix 1_7 fields the update leaves unset survive`() {
        val known = entry()

        val merged = known.mergedWithDetails(SManga.create())

        assertEquals(known.memo, merged.memo)
        assertEquals(listOf("Boys, Love", "Drama"), merged.genres)
        assertEquals(SManga.ContentRating.Mature, merged.contentRating)
        assertEquals(mapOf(SManga.Tracker.AniList to "1"), merged.trackers)
        assertEquals("https://img.test/banner.jpg", merged.banner)
        assertEquals(SManga.ReadingMode.LongStrip, merged.readingMode)
        assertEquals(listOf("Alt"), merged.altTitles)
    }

    @Test
    fun `tachiyomix 1_7 fields the update sets win, trackers are added`() {
        val known = entry()
        val update =
            SManga.create().apply {
                genres = listOf("Action")
                contentRating = SManga.ContentRating.Teen
                trackers = mapOf(SManga.Tracker.MyAnimeList to "2")
                memo = JsonObject(mapOf("id" to JsonPrimitive(9)))
                update_strategy = UpdateStrategy.ONLY_FETCH_ONCE
                initialized = true
            }

        val merged = known.mergedWithDetails(update)

        assertEquals(listOf("Action"), merged.genres)
        assertEquals(SManga.ContentRating.Teen, merged.contentRating)
        assertEquals(mapOf(SManga.Tracker.AniList to "1", SManga.Tracker.MyAnimeList to "2"), merged.trackers)
        assertEquals(update.memo, merged.memo)
        assertEquals(UpdateStrategy.ONLY_FETCH_ONCE, merged.update_strategy)
        assertTrue(merged.initialized)
    }

    private fun entry(): SManga =
        SManga.create().apply {
            url = "/manga/1"
            title = "Known title"
            author = "Known author"
            description = "Old description"
            genres = listOf("Boys, Love", "Drama")
            contentRating = SManga.ContentRating.Mature
            trackers = mapOf(SManga.Tracker.AniList to "1")
            banner = "https://img.test/banner.jpg"
            readingMode = SManga.ReadingMode.LongStrip
            altTitles = listOf("Alt")
            memo = JsonObject(mapOf("token" to JsonPrimitive("abc")))
        }
}
