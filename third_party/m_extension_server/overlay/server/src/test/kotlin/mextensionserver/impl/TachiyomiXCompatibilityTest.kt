package mextensionserver.impl

import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import mextensionserver.model.ChapterData
import mextensionserver.model.JChapter
import mextensionserver.model.JManga
import mextensionserver.model.JPage
import mextensionserver.model.MangaData
import rx.Observable
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertSame
import kotlin.test.assertTrue

class TachiyomiXCompatibilityTest {
    @AfterTest
    fun clearMetadataCache() {
        MihonMetadataCache.clear()
    }

    @Test
    fun `details endpoint uses native combined update API`() {
        val source = NativeSource()

        val result = invokeDetails(source)

        assertEquals("Updated title", result.title)
        assertEquals("/manga", result.url)
        assertEquals(listOf(UpdateRequest(fetchDetails = true, fetchChapters = false)), source.requests)
    }

    @Test
    fun `chapters endpoint uses native combined update API`() {
        val source = NativeSource()

        val result = invokeChapters(source)

        assertEquals(listOf("Chapter 1"), result.map(JChapter::name))
        assertEquals(listOf(UpdateRequest(fetchDetails = false, fetchChapters = true)), source.requests)
    }

    @Test
    fun `legacy catalogue source falls back to split APIs`() =
        runBlocking {
            val source = LegacySource()
            val manga = newManga("Original title")
            val existingChapters = listOf(newChapter("Existing chapter"))

            val details =
                source.getMangaUpdate(
                    manga = manga,
                    chapters = existingChapters,
                    fetchDetails = true,
                    fetchChapters = false,
                )
            val chapters =
                source.getMangaUpdate(
                    manga = manga,
                    chapters = existingChapters,
                    fetchDetails = false,
                    fetchChapters = true,
                )

            assertEquals("Legacy details", details.manga().title)
            assertSame(existingChapters, details.chapters())
            assertSame(manga, chapters.manga())
            assertEquals(listOf("Legacy chapter"), chapters.chapters().map(SChapter::name))
            assertEquals(1, source.detailsRequests)
            assertEquals(1, source.chapterRequests)
        }

    @Test
    fun `manga and chapter models retain 1_6 memo metadata`() {
        val memo = buildJsonObject { put("token", JsonPrimitive("value")) }
        val manga = newManga("Title").apply { this.memo = memo }
        val chapter = newChapter("Chapter").apply { this.memo = memo }

        assertSame(memo, manga.memo)
        assertSame(memo, chapter.memo)
    }

    @Test
    fun `memo metadata survives stateless bridge models`() {
        val source = NativeSource()
        val memo = buildJsonObject { put("id", JsonPrimitive(42)) }
        val originalManga = newManga("Title").apply { this.memo = memo }
        val originalChapter = newChapter("Chapter").apply { this.memo = memo }
        val restoredManga = newManga("Title")
        val restoredChapter = newChapter("Chapter")

        MihonMetadataCache.remember(source, originalManga)
        MihonMetadataCache.remember(source, originalChapter)
        MihonMetadataCache.restore(source, restoredManga)
        MihonMetadataCache.restore(source, restoredChapter)

        assertSame(memo, restoredManga.memo)
        assertSame(memo, restoredChapter.memo)
    }

    @Test
    fun `details and chapters endpoints read the 1_7 callback update`() {
        val source = CallbackSource()

        val details = invokeDetails(source)
        val chapters = invokeChapters(source)

        assertEquals("Callback title", details.title)
        assertEquals(listOf("Callback chapter"), chapters.map(JChapter::name))
        assertEquals(1, source.mangaCalls)
        assertEquals(1, source.chapterCalls)
    }

    @Test
    fun `1_6 value update keeps the getters 1_6 extensions link against`() {
        val manga = newManga("Value title")
        val chapters = listOf(newChapter("Value chapter"))
        val update = SMangaUpdate(manga, chapters)

        // Descriptors a 1.6 dex calls: getManga()SManga / getChapters()List, not the 1.7 callbacks.
        val getManga = SMangaUpdate::class.java.methods.single { it.name == "getManga" && it.returnType == SManga::class.java }
        val getChapters =
            SMangaUpdate::class.java.methods.single { it.name == "getChapters" && it.returnType == List::class.java }
        val valueConstructor = SMangaUpdate::class.java.getConstructor(SManga::class.java, List::class.java)

        assertSame(manga, getManga.invoke(update))
        assertSame(chapters, getChapters.invoke(update))
        assertSame(manga, getManga.invoke(valueConstructor.newInstance(manga, chapters)))
        runBlocking { assertSame(manga, update.manga()) }
    }

    @Test
    @Suppress("DEPRECATION")
    fun `1_7 list and number fields back the legacy ones`() {
        val manga = SManga.create().apply { url = "/m" }
        val chapter = SChapter.create().apply { url = "/c" }

        manga.genres = listOf("Action", "Slice of life")
        chapter.scanlators = listOf("Group A", "Group B")
        chapter.number = "12a"

        assertEquals("Action, Slice of life", manga.genre)
        assertEquals("Group A, Group B", chapter.scanlator)
        assertEquals(12.1f, chapter.chapter_number, absoluteTolerance = 0.0001f)

        manga.genre = "Drama, Comedy"
        chapter.scanlator = "Solo"
        chapter.chapter_number = 3.5f

        assertEquals(listOf("Drama", "Comedy"), manga.genres)
        assertEquals(listOf("Solo"), chapter.scanlators)
        assertEquals("3.5", chapter.number)
    }

    @Test
    fun `page list numbers pages by position, not by the 1_7-less index`() {
        val source =
            PageSource(
                listOf(
                    Page("/p1", "https://img.test/1.jpg"),
                    Page("/p2", "https://img.test/2.jpg", musicKey = "https://music.test/2.mp3"),
                ),
            )

        val pages = invokePages(source)

        assertEquals(listOf(0, 1), pages.map(JPage::index))
        assertEquals(listOf("https://img.test/1.jpg", "https://img.test/2.jpg"), pages.map(JPage::imageUrl))
        assertFailsWith<IllegalStateException> {
            @Suppress("DEPRECATION")
            source.pages.first().index
        }
    }

    @Test
    @Suppress("DEPRECATION")
    fun `1_7 metadata survives stateless bridge models`() {
        val source = NativeSource()
        val original =
            newManga("Title").apply {
                genres = listOf("Boys, Love", "Drama")
                contentRating = SManga.ContentRating.Mature
                trackers = mapOf(SManga.Tracker.AniList to "123")
                readingMode = SManga.ReadingMode.LongStrip
                banner = "https://img.test/banner.jpg"
            }
        val originalChapter =
            newChapter("Chapter").apply {
                number = "12a"
                volume = "3"
                scanlators = listOf("A, B team")
                hasMusic = true
                thumbnail = SChapter.Thumbnail("https://img.test/t.jpg", 0.7)
            }
        MihonMetadataCache.remember(source, original)
        MihonMetadataCache.remember(source, originalChapter)

        // Rebuilt from the wire fields only, as MihonInvoker.toSManga / toSChapter do.
        val fromWire = newManga("Title").apply { genre = original.genre }
        val chapterFromWire =
            newChapter("Chapter").apply {
                chapter_number = originalChapter.chapter_number
                scanlator = originalChapter.scanlator
            }
        MihonMetadataCache.restore(source, fromWire)
        MihonMetadataCache.restore(source, chapterFromWire)

        assertEquals(listOf("Boys, Love", "Drama"), fromWire.genres)
        assertEquals(SManga.ContentRating.Mature, fromWire.contentRating)
        assertEquals(mapOf(SManga.Tracker.AniList to "123"), fromWire.trackers)
        assertEquals(SManga.ReadingMode.LongStrip, fromWire.readingMode)
        assertEquals("https://img.test/banner.jpg", fromWire.banner)
        assertEquals("12a", chapterFromWire.number)
        assertEquals("3", chapterFromWire.volume)
        assertEquals(listOf("A, B team"), chapterFromWire.scanlators)
        assertTrue(chapterFromWire.hasMusic)
        assertEquals("https://img.test/t.jpg", chapterFromWire.thumbnail?.url)

        // A value the host changed wins over the snapshot.
        val edited = newManga("Title").apply { genre = "Horror" }
        MihonMetadataCache.restore(source, edited)
        assertEquals(listOf("Horror"), edited.genres)
    }

    private fun invokeDetails(source: Source): JManga {
        val method =
            MihonInvoker::class.java.getDeclaredMethod(
                "invokeGetDetailsManga",
                Source::class.java,
                MangaData::class.java,
            )
        method.isAccessible = true
        return method.invoke(MihonInvoker, source, mangaData()) as JManga
    }

    @Suppress("UNCHECKED_CAST")
    private fun invokeChapters(source: Source): List<JChapter> {
        val method =
            MihonInvoker::class.java.getDeclaredMethod(
                "invokeGetChapterList",
                Source::class.java,
                MangaData::class.java,
            )
        method.isAccessible = true
        return method.invoke(MihonInvoker, source, mangaData()) as List<JChapter>
    }

    @Suppress("UNCHECKED_CAST")
    private fun invokePages(source: Source): List<JPage> {
        val method =
            MihonInvoker::class.java.getDeclaredMethod(
                "invokeGetPageList",
                Source::class.java,
                ChapterData::class.java,
            )
        method.isAccessible = true
        return method.invoke(MihonInvoker, source, ChapterData("/chapter", "Chapter", 0L, 1f, null)) as List<JPage>
    }

    private data class UpdateRequest(
        val fetchDetails: Boolean,
        val fetchChapters: Boolean,
    )

    private class NativeSource : Source {
        override val id = 1L
        override val name = "Native 1.6 source"
        val requests = mutableListOf<UpdateRequest>()

        override suspend fun getMangaUpdate(
            manga: SManga,
            chapters: List<SChapter>,
            fetchDetails: Boolean,
            fetchChapters: Boolean,
        ): SMangaUpdate {
            requests += UpdateRequest(fetchDetails, fetchChapters)
            return SMangaUpdate(
                manga = if (fetchDetails) newManga("Updated title").apply { url = "" } else manga,
                chapters = if (fetchChapters) listOf(newChapter("Chapter 1")) else chapters,
            )
        }

        override suspend fun getMangaDetails(manga: SManga): SManga = error("The bridge must use getMangaUpdate")

        override suspend fun getChapterList(manga: SManga): List<SChapter> = error("The bridge must use getMangaUpdate")
    }

    /** A tachiyomix 1.7 source: returns the callback form and implements nothing else. */
    private class CallbackSource : Source {
        override val id = 3L
        override val name = "Callback 1.7 source"
        var mangaCalls = 0
        var chapterCalls = 0

        override suspend fun getMangaUpdate(
            manga: SManga,
            chapters: List<SChapter>,
            fetchDetails: Boolean,
            fetchChapters: Boolean,
        ): SMangaUpdate =
            SMangaUpdate(
                manga = {
                    mangaCalls++
                    newManga("Callback title")
                },
                chapters = {
                    chapterCalls++
                    listOf(newChapter("Callback chapter"))
                },
            )
    }

    private class PageSource(
        val pages: List<Page>,
    ) : Source {
        override val id = 4L
        override val name = "Page source"

        override suspend fun getPageList(chapter: SChapter): List<Page> = pages
    }

    private class LegacySource : CatalogueSource {
        override val id = 2L
        override val name = "Legacy source"
        override val lang = "en"
        override val supportsLatest = false
        var detailsRequests = 0
        var chapterRequests = 0

        override fun fetchMangaDetails(manga: SManga): Observable<SManga> {
            detailsRequests++
            return Observable.just(newManga("Legacy details"))
        }

        override fun fetchChapterList(manga: SManga): Observable<List<SChapter>> {
            chapterRequests++
            return Observable.just(listOf(newChapter("Legacy chapter")))
        }
    }

    private companion object {
        fun newManga(title: String): SManga =
            SManga.create().apply {
                url = "/manga"
                this.title = title
            }

        fun newChapter(name: String): SChapter =
            SChapter.create().apply {
                url = "/chapter"
                this.name = name
            }

        fun mangaData() =
            MangaData(
                url = "/manga",
                title = "Original title",
                artist = null,
                author = null,
                description = null,
                genre = null,
                status = 0,
                thumbnail_url = null,
                initialized = false,
            )
    }
}
