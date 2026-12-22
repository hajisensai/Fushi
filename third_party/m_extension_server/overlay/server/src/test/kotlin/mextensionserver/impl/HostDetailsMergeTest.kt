package mextensionserver.impl

import eu.kanade.tachiyomi.animesource.model.AnimeUpdateStrategy
import eu.kanade.tachiyomi.animesource.model.FetchType
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.UpdateStrategy
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The details merge both hosts share (HostDetailsMerge.kt, BUG-6270 / BUG-1767). */
class HostDetailsMergeTest {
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

    @Test
    fun `anime identity, memo and lib 16 fields survive an update that leaves them unset`() {
        val known = animeEntry()
        val update = SAnime.create() // fresh parser object: url never set
        update.description = "New description"
        update.fetch_type = FetchType.Seasons

        val merged = known.mergedWithDetails(update)

        assertEquals("/anime/1", merged.url)
        assertEquals("Known title", merged.title)
        assertEquals("New description", merged.description)
        assertEquals("Known author", merged.author)
        assertEquals(known.memo, merged.memo)
        assertEquals("https://img.test/bg.jpg", merged.background_url)
        assertEquals(2.0, merged.season_number)
        // As in Aniyomi's copyFrom: the details parse decides how the entry expands.
        assertEquals(FetchType.Seasons, merged.fetch_type)
    }

    @Test
    fun `anime values the update sets win`() {
        val update =
            SAnime.create().apply {
                title = "New title"
                background_url = "https://img.test/new.jpg"
                season_number = 3.0
                status = SAnime.COMPLETED
                update_strategy = AnimeUpdateStrategy.ONLY_FETCH_ONCE
                memo = JsonObject(mapOf("id" to JsonPrimitive(9)))
                initialized = true
            }

        val merged = animeEntry().mergedWithDetails(update)

        assertEquals("New title", merged.title)
        assertEquals("https://img.test/new.jpg", merged.background_url)
        assertEquals(3.0, merged.season_number)
        assertEquals(SAnime.COMPLETED, merged.status)
        assertEquals(AnimeUpdateStrategy.ONLY_FETCH_ONCE, merged.update_strategy)
        assertEquals(update.memo, merged.memo)
        assertTrue(merged.initialized)
    }

    private fun animeEntry(): SAnime =
        SAnime.create().apply {
            url = "/anime/1"
            title = "Known title"
            author = "Known author"
            background_url = "https://img.test/bg.jpg"
            season_number = 2.0
            memo = JsonObject(mapOf("token" to JsonPrimitive("abc")))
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
