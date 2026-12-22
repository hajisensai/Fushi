package mextensionserver.impl

import eu.kanade.tachiyomi.animesource.model.AnimeFilter
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.source.model.Filter
import eu.kanade.tachiyomi.source.model.FilterList
import mextensionserver.model.JFilterList
import mextensionserver.model.JGroupFilter
import mextensionserver.model.JSortFilter
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * The host's filter values (JFilterList) laid onto a source's own filters, for both
 * extension ecosystems. Both converters read every value the same way; they once differed,
 * and a grouped anime text filter was set to its own name instead of the host's text.
 */
class FilterConversionTest {
    @Test
    fun `manga filters take every kind of host value`() {
        val select = MangaSelect()
        val check = MangaCheck("Check")
        val tri = MangaTri("Tri")
        val text = MangaText("Text")
        val sort = MangaSort()
        val groupCheck = MangaCheck("Child check")
        val groupText = MangaText("Child text")
        val untouched = MangaText("Not sent")
        val group = MangaGroup(listOf(groupCheck, groupText))

        invoke("convertFilterList", FilterList(select, check, tri, text, sort, group, untouched), hostValues())

        assertEquals(2, select.state)
        assertEquals(true, check.state)
        assertEquals(Filter.TriState.STATE_EXCLUDE, tri.state)
        assertEquals("query", text.state)
        assertEquals(Filter.Sort.Selection(1, false), sort.state)
        assertEquals(true, groupCheck.state)
        assertEquals("inner", groupText.state)
        assertEquals("kept", untouched.state)
    }

    @Test
    fun `anime filters take every kind of host value`() {
        val select = AnimeSelect()
        val check = AnimeCheck("Check")
        val tri = AnimeTri("Tri")
        val text = AnimeText("Text")
        val sort = AnimeSort()
        val groupCheck = AnimeCheck("Child check")
        val groupText = AnimeText("Child text")
        val untouched = AnimeText("Not sent")
        val group = AnimeGroup(listOf(groupCheck, groupText))

        invoke("convertAnimeFilterList", AnimeFilterList(select, check, tri, text, sort, group, untouched), hostValues())

        assertEquals(2, select.state)
        assertEquals(true, check.state)
        assertEquals(AnimeFilter.TriState.STATE_EXCLUDE, tri.state)
        assertEquals("query", text.state)
        assertEquals(AnimeFilter.Sort.Selection(1, false), sort.state)
        assertEquals(true, groupCheck.state)
        // Was the filter's own name ("Child text") before both converters read one accessor.
        assertEquals("inner", groupText.state)
        assertEquals("kept", untouched.state)
    }

    @Test
    fun `values the host leaves out keep a top-level filter as it was`() {
        val text = MangaText("Text")
        val sort = MangaSort()

        invoke(
            "convertFilterList",
            FilterList(text, sort),
            listOf(
                value("Text"),
                value("Sort", stateSort = JSortFilter(ascending = null, index = 1)),
            ),
        )

        assertEquals("kept", text.state)
        assertEquals(null, sort.state)
    }

    private fun hostValues(): List<JFilterList> =
        listOf(
            value("Select", stateInt = 2),
            value("Check", stateList = listOf(child("Check", stateBoolean = true))),
            value("Tri", stateInt = Filter.TriState.STATE_EXCLUDE),
            value("Text", stateString = "query"),
            value("Sort", stateSort = JSortFilter(ascending = false, index = 1)),
            value(
                "Group",
                stateList =
                    listOf(
                        child("Child check", stateBoolean = true),
                        child("Child text", stateString = "inner"),
                    ),
            ),
        )

    private fun value(
        name: String,
        stateString: String? = null,
        stateInt: Int? = null,
        stateList: List<JGroupFilter>? = null,
        stateSort: JSortFilter? = null,
    ) = JFilterList(name, null, stateString, stateInt, stateList, stateSort)

    private fun child(
        name: String,
        stateBoolean: Boolean? = null,
        stateString: String? = null,
    ) = JGroupFilter(name, null, stateBoolean, null, stateString)

    private fun invoke(
        name: String,
        filters: Any,
        values: List<JFilterList>,
    ) {
        val method = MihonInvoker::class.java.getDeclaredMethod(name, filters.javaClass, List::class.java)
        method.isAccessible = true
        method.invoke(MihonInvoker, filters, values)
    }

    private class MangaSelect : Filter.Select<String>("Select", arrayOf("a", "b", "c"))

    private class MangaCheck(
        name: String,
    ) : Filter.CheckBox(name)

    private class MangaTri(
        name: String,
    ) : Filter.TriState(name)

    private class MangaText(
        name: String,
    ) : Filter.Text(name, "kept")

    private class MangaSort : Filter.Sort("Sort", arrayOf("a", "b"))

    private class MangaGroup(
        children: List<Filter<*>>,
    ) : Filter.Group<Filter<*>>("Group", children)

    private class AnimeSelect : AnimeFilter.Select<String>("Select", arrayOf("a", "b", "c"))

    private class AnimeCheck(
        name: String,
    ) : AnimeFilter.CheckBox(name)

    private class AnimeTri(
        name: String,
    ) : AnimeFilter.TriState(name)

    private class AnimeText(
        name: String,
    ) : AnimeFilter.Text(name, "kept")

    private class AnimeSort : AnimeFilter.Sort("Sort", arrayOf("a", "b"))

    private class AnimeGroup(
        children: List<AnimeFilter<*>>,
    ) : AnimeFilter.Group<AnimeFilter<*>>("Group", children)
}
