package mextensionserver.impl

import android.content.pm.PackageInfo
import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.FetchType
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import mextensionserver.model.AnimeData
import mextensionserver.model.EpisodeData
import mextensionserver.model.JAnime
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.net.URLClassLoader
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * BUG-6270, anime side: the anime wire carries nine fields, so the lib 16 / 17 fields a
 * source sets (memo, background_url, fetch_type, season_number, episode summary, ...) used
 * to come back blank on its next call. They must reach the source again through the
 * stateless bridge, and a details update must not drop them.
 */
class AnimeBridgeMetadataTest {
    @AfterTest
    fun clearMetadataCache() {
        MihonMetadataCache.clear()
    }

    @Test
    fun `anime fields the wire lacks reach the source on its next calls`() {
        val source = RecordingSource()

        invoke<Any>("invokeGetPopularAnime", source, 1, Int::class.javaPrimitiveType!!)
        val details = invoke<JAnime>("invokeGetDetailsAnime", source, wireAnime(), AnimeData::class.java)

        // Details received the listing's memo, and its result (a fresh object without url)
        // kept the entry's identity.
        assertEquals(LISTING_MEMO, source.detailsSaw?.memo)
        assertEquals("/anime/1", details.url)
        assertEquals("Details description", details.description)

        invoke<List<SEpisode>>("invokeGetEpisodeList", source, wireAnime(), AnimeData::class.java)
        val episodesSaw = source.episodesSaw!!
        // The details result had no memo of its own, so the listing's survives the merge.
        assertEquals(LISTING_MEMO, episodesSaw.memo)
        assertEquals("https://img.test/bg.jpg", episodesSaw.background_url)
        assertEquals(FetchType.Episodes, episodesSaw.fetch_type)
        assertEquals(2.0, episodesSaw.season_number)

        // The video path rebuilds the episode from the wire through the same converter.
        val episode = EpisodeData("/episode/1", "Episode 1", 0L, 1f, null).toSEpisode(source)
        assertEquals(EPISODE_MEMO, episode.memo)
        assertEquals("Summary", episode.summary)
        assertEquals("https://img.test/preview.jpg", episode.preview_url)
        assertTrue(episode.fillermark)
    }

    @Test
    fun `unloading an anime extension drops its snapshots`() {
        val source = RecordingSource()
        invoke<Any>("invokeGetPopularAnime", source, 1, Int::class.javaPrimitiveType!!)
        assertEquals(LISTING_MEMO, wireAnime().toSAnime(source).memo)

        MExtensionServerLoader
            .LoadedExtension(
                sources = listOf(source),
                packageInfo = PackageInfo(),
                jarFile = File.createTempFile("anime-extension", ".jar"),
                classLoader = URLClassLoader(emptyArray()),
            ).close()

        val anime = wireAnime().toSAnime(source)
        assertEquals(JsonObject(emptyMap()), anime.memo)
        assertEquals(null, anime.background_url)
    }

    @Suppress("UNCHECKED_CAST")
    private fun <T> invoke(
        name: String,
        source: AnimeCatalogueSource,
        argument: Any,
        argumentType: Class<*>,
    ): T {
        val method = MihonInvoker::class.java.getDeclaredMethod(name, AnimeCatalogueSource::class.java, argumentType)
        method.isAccessible = true
        return method.invoke(MihonInvoker, source, argument) as T
    }

    private fun wireAnime(): AnimeData = AnimeData("/anime/1", "Title", null, null, null, null, 1, null, false)

    private class RecordingSource : AnimeHttpSource() {
        override val name = "recording"
        override val lang = "en"
        override val baseUrl = "https://recording.example"
        override val supportsLatest = false

        var detailsSaw: SAnime? = null
        var episodesSaw: SAnime? = null

        override suspend fun getPopularAnime(page: Int): AnimesPage =
            AnimesPage(
                listOf(
                    SAnime.create().apply {
                        url = "/anime/1"
                        title = "Title"
                        background_url = "https://img.test/bg.jpg"
                        season_number = 2.0
                        memo = LISTING_MEMO
                    },
                ),
                hasNextPage = false,
            )

        override suspend fun getAnimeDetails(anime: SAnime): SAnime {
            detailsSaw = anime
            return SAnime.create().apply { description = "Details description" }
        }

        override suspend fun getEpisodeList(anime: SAnime): List<SEpisode> {
            episodesSaw = anime
            return listOf(
                SEpisode.create().apply {
                    url = "/episode/1"
                    name = "Episode 1"
                    summary = "Summary"
                    preview_url = "https://img.test/preview.jpg"
                    fillermark = true
                    memo = EPISODE_MEMO
                },
            )
        }

        override fun popularAnimeRequest(page: Int): Request = throw UnsupportedOperationException()

        override fun popularAnimeParse(response: Response): AnimesPage = throw UnsupportedOperationException()

        override fun searchAnimeRequest(
            page: Int,
            query: String,
            filters: AnimeFilterList,
        ): Request = throw UnsupportedOperationException()

        override fun searchAnimeParse(response: Response): AnimesPage = throw UnsupportedOperationException()

        override fun latestUpdatesRequest(page: Int): Request = throw UnsupportedOperationException()

        override fun latestUpdatesParse(response: Response): AnimesPage = throw UnsupportedOperationException()

        override fun animeDetailsParse(response: Response): SAnime = throw UnsupportedOperationException()

        override fun episodeListParse(response: Response): List<SEpisode> = throw UnsupportedOperationException()
    }

    private companion object {
        val LISTING_MEMO = JsonObject(mapOf("listing" to JsonPrimitive(1)))
        val EPISODE_MEMO = JsonObject(mapOf("episode" to JsonPrimitive(1)))
    }
}
