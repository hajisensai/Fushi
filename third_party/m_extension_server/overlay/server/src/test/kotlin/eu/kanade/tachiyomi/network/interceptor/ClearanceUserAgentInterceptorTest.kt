package eu.kanade.tachiyomi.network.interceptor

import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import kotlin.test.Test
import kotlin.test.assertEquals

/** BUG-6371: a clearance only works with the User-Agent of the browser that earned it. */
class ClearanceUserAgentInterceptorTest {
    private val userAgents = ClearanceUserAgents()

    private fun report(
        cookie: Cookie? = null,
        userAgent: String? = "WebKit/1",
        passes: Map<String, String> = emptyMap(),
        site: String = "raw.test",
    ) = userAgents.replaceForSite(site, listOfNotNull(cookie?.let { it to userAgent }), passes)

    private fun clearance(
        domain: String = "raw.test",
        name: String = CLOUDFLARE_CLEARANCE_COOKIE,
        expiresAt: Long = Long.MAX_VALUE,
    ) = Cookie
        .Builder()
        .name(name)
        .value("token")
        .domain(domain)
        .expiresAt(expiresAt)
        .build()

    /** The User-Agent that leaves the client, and the one an extension's interceptor sees. */
    private fun send(url: String): Pair<String?, String?> {
        var seenByExtension: String? = null
        var sent: String? = null
        val shared =
            OkHttpClient
                .Builder()
                .addInterceptor(ClearanceUserAgentInterceptor(userAgents))
                .build()
        // Extensions extend the shared client, so theirs always run after ours.
        val extension =
            shared
                .newBuilder()
                .addInterceptor { chain ->
                    seenByExtension = chain.request().header("User-Agent")
                    chain.proceed(chain.request())
                }.addInterceptor { chain ->
                    sent = chain.request().header("User-Agent")
                    Response
                        .Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body("".toResponseBody())
                        .build()
                }.build()
        extension
            .newCall(
                Request
                    .Builder()
                    .url(url)
                    .header("User-Agent", "Source/1")
                    .build(),
            ).execute()
            .close()
        return seenByExtension to sent
    }

    @Test
    fun `requests carrying a clearance use the browser's user agent`() {
        report(clearance())

        assertEquals("WebKit/1" to "WebKit/1", send("https://raw.test/top.json"))
        assertEquals("WebKit/1" to "WebKit/1", send("https://api.raw.test/top.json"))
    }

    @Test
    fun `other sites keep the source's own user agent`() {
        report(clearance())

        assertEquals("Source/1" to "Source/1", send("https://elsewhere.test/"))
        assertEquals("Source/1" to "Source/1", send("https://notraw.test/"))
    }

    @Test
    fun `ordinary cookies never change the user agent`() {
        report(clearance(name = "session"))

        assertEquals("Source/1" to "Source/1", send("https://raw.test/"))
    }

    @Test
    fun `an expired clearance stops applying`() {
        report(clearance(expiresAt = System.currentTimeMillis() - 1))

        assertEquals("Source/1" to "Source/1", send("https://raw.test/"))
    }

    @Test
    fun `the latest clearance wins and one of unknown origin releases the override`() {
        report(clearance())
        report(clearance(), "WebKit/2")
        assertEquals("WebKit/2", userAgents.userAgentFor("https://raw.test/".toHttpUrl()))

        report(clearance(), null)
        assertEquals("Source/1" to "Source/1", send("https://raw.test/"))
    }

    // The site refused the source's User-Agent but never challenged the browser: there is
    // no clearance, and a retry that kept the source's User-Agent would be refused forever.
    @Test
    fun `a host that let the browser in without a clearance gets its user agent too`() {
        report(passes = mapOf("raw.test" to "WebKit/1"))

        assertEquals("WebKit/1" to "WebKit/1", send("https://raw.test/top.json"))
        // Only the host that was verified: nothing is known about the others.
        assertEquals("Source/1" to "Source/1", send("https://api.raw.test/top.json"))
        assertEquals("Source/1" to "Source/1", send("https://elsewhere.test/"))
    }

    @Test
    fun `each report replaces what was known about that site and only that site`() {
        report(clearance(domain = "other.test"), userAgent = "Other/1", site = "other.test")
        report(clearance())

        report(passes = mapOf("raw.test" to "WebKit/2"))
        assertEquals("WebKit/2" to "WebKit/2", send("https://raw.test/"))

        report()
        assertEquals("Source/1" to "Source/1", send("https://raw.test/"))
        assertEquals("Other/1" to "Other/1", send("https://other.test/"))
    }
}
