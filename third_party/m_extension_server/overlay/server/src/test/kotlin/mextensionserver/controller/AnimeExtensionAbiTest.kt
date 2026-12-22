package mextensionserver.controller

import mextensionserver.ExtensionAbiRefs
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * Every host member a real Aniyomi extension links against must exist with the
 * exact JVM descriptor (`anime-extension-abi-refs.txt`, extracted from the dex of
 * extensions-lib 14, 16 and 17 APKs). Source-level compatibility proves nothing
 * here: a dex links by descriptor, so a reshaped data class or a moved `suspend`
 * modifier compiles fine on the host and then dies with `NoSuchMethodError` on
 * the first call from an extension (the lib-17 refusal in feedback gRSPNbJjqT was
 * the visible half of that problem; this pins the invisible half).
 */
class AnimeExtensionAbiTest {
    @Test
    fun `every member real extensions link against resolves on the host`() {
        val resource = "/anime-extension-abi-refs.txt"
        val lines = ExtensionAbiRefs.lines(resource)
        assertTrue(lines.size > 100, "fixture unexpectedly small: ${lines.size}")
        val missing = ExtensionAbiRefs.missing(resource)
        if (missing.isNotEmpty()) {
            fail("Host is missing ${missing.size} extension-linked member(s):\n" + missing.joinToString("\n"))
        }
    }
}
