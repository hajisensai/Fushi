package mextensionserver.controller

import mextensionserver.ExtensionAbiRefs
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * Every host member a Mihon (manga) extension can link against must exist with the exact
 * JVM descriptor (`manga-extension-abi-refs.txt`):
 *
 * - what real tachiyomix 1.7 APKs reference (keiyoushi since 2026-12-15). The host lacking
 *   `SManga$ContentRating` failed every rebuilt keiyoushi source with `NoClassDefFoundError`
 *   on its first call, even though the sources check support first (BUG-6270);
 * - every public / protected member the extensions-lib 1.4 / tachiyomix 1.6 host offered,
 *   which the extensions built before 1.7 link against. The 1.7 union must not drop any.
 *
 * Regenerate the fixture with `tool/mihon/extract_extension_abi_refs.py` (see its header).
 */
class MangaExtensionAbiTest {
    @Test
    fun `every member manga extensions link against resolves on the host`() {
        val resource = "/manga-extension-abi-refs.txt"
        val lines = ExtensionAbiRefs.lines(resource)
        assertTrue(lines.size > 300, "fixture unexpectedly small: ${lines.size}")
        val missing = ExtensionAbiRefs.missing(resource)
        if (missing.isNotEmpty()) {
            fail("Host is missing ${missing.size} extension-linked member(s):\n" + missing.joinToString("\n"))
        }
    }
}
