package mextensionserver.controller

import mextensionserver.ExtensionAbiRefs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Page images reach an extension through `android.graphics`: many sites serve shuffled pages and
 * the extension cuts them up and draws them back in order. AndroidCompat covers only part of
 * that package, and the gap shows only when a page is opened (BUG-6388), so every member that
 * published extensions reference must exist with a real body.
 *
 * Regenerate the fixture with `tool/mihon/extract_extension_abi_refs.py` (see its header).
 */
class AndroidGraphicsAbiTest {
    private val refs = ExtensionAbiRefs.lines("/android-graphics-abi-refs.txt")
    private val knownGaps = ExtensionAbiRefs.lines("/android-graphics-known-gaps.txt").toSet()

    @Test
    fun `every android graphics member extensions use has a real implementation`() {
        assertTrue(refs.size > 100, "fixture unexpectedly small: ${refs.size}")
        val missing = ExtensionAbiRefs.missing("/android-graphics-abi-refs.txt").toSet()
        val gaps = refs.filter { it in missing || ExtensionAbiRefs.isStub(it) }.toSet()
        assertEquals("", (gaps - knownGaps).sorted().joinToString("\n"), "missing or stub-only members")
        assertEquals("", (knownGaps - gaps).sorted().joinToString("\n"), "implemented: drop from the known gaps")
    }
}
