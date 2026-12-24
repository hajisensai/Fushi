package mextensionserver.controller

import android.app.Application
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import eu.kanade.tachiyomi.network.NetworkHelper
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Pins the host <-> sidecar cookie wire (BUG-2425).
 *
 * The literal below is duplicated in the host's
 * `fushi/test/media/manga/mihon_cookie_jar_test.dart`. That duplication is the
 * point: each side has its own encoder/decoder, and a shape change that keeps
 * one side self-consistent still passes that side's own tests while the pair
 * stops working. Pinning one payload in both suites is the only assertion that
 * fails when they drift.
 */
class SourceCookieInjectionTest {
    private val mapper = jacksonObjectMapper()

    private val wire =
        "W3sibmFtZSI6InNlc3Npb24iLCJ2YWx1ZSI6ImFiYyIsImRvbWFpbiI6Im1lbWJlci5ib29rd2Fsa2VyLmpwIiwicGF0aCI6" +
            "Ii8iLCJzZWN1cmUiOnRydWUsImhvc3RPbmx5Ijp0cnVlLCJleHBpcmVzQXQiOjE3ODkwMDAwMDAwMDB9LHsibmFtZSI6ImNz" +
            "cmYiLCJ2YWx1ZSI6Ing7eSx6IiwiZG9tYWluIjoiYm9va3dhbGtlci5qcCIsInBhdGgiOiIvIiwic2VjdXJlIjpmYWxzZX1d"

    /** Host -> sidecar only: what a browser's clearance looks like (BUG-6386). */
    private val hostWire =
        "W3sibmFtZSI6ImNmX2NsZWFyYW5jZSIsInZhbHVlIjoidG9rIiwiZG9tYWluIjoic29yYXJhdy5leGFtcGxlIiwicGF0aCI6" +
            "Ii8iLCJzZWN1cmUiOnRydWUsImV4cGlyZXNBdCI6NDEwMjQ0NDgwMDAwMCwidXNlckFnZW50IjoiTW96aWxsYS81LjAgKFgx" +
            "MTsgTGludXggeDg2XzY0KSBBcHBsZVdlYktpdC82MDUuMS4xNSAoS0hUTUwsIGxpa2UgR2Vja28pIFZlcnNpb24vMjYuMCBT" +
            "YWZhcmkvNjA1LjEuMTUifV0="

    @Test
    fun `the host's user agent travels with its cookie`() {
        val (cookie, userAgent) = SourceCookieInjection.decodeHostCookies(hostWire).single()

        assertEquals("cf_clearance", cookie.name)
        assertEquals("soraraw.example", cookie.domain)
        assertEquals(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            userAgent,
        )
        // Cookies without one keep working and simply leave the source's own in place.
        assertTrue(SourceCookieInjection.decodeHostCookies(wire).all { it.userAgent == null })
    }

    @Test
    fun `a user agent OkHttp would refuse as a header is ignored`() {
        val payload =
            java.util.Base64.getEncoder().encodeToString(
                """[{"name":"cf_clearance","value":"x","domain":"a.test","userAgent":"bad\nvalue"}]""".toByteArray(),
            )
        assertNull(SourceCookieInjection.decodeHostCookies(payload).single().userAgent)
    }

    /** host-only + secure + persistent: the three attributes a flat header loses. */
    private fun loginCookie() =
        Cookie
            .Builder()
            .name("session")
            .value("abc")
            .hostOnlyDomain("member.bookwalker.jp")
            .path("/")
            .secure()
            .expiresAt(1789000000000L)
            .build()

    private fun sessionCookie() =
        Cookie
            .Builder()
            .name("csrf")
            // Semicolon and comma survive only because the payload is base64'd;
            // a raw JSON header value would be cut here by header parsing.
            .value("x;y,z")
            .domain("bookwalker.jp")
            .path("/")
            .build()

    @Test
    fun `wire payload matches the shape the host decodes`() {
        assertEquals(wire, SourceCookieInjection.encodeCookies(mapper, listOf(loginCookie(), sessionCookie())))
    }

    @Test
    fun `decoding the host's payload restores every attribute`() {
        val decoded = SourceCookieInjection.decodeCookies(wire)

        assertEquals(2, decoded.size)
        val login = decoded[0]
        assertEquals("session", login.name)
        assertEquals("abc", login.value)
        assertEquals("member.bookwalker.jp", login.domain)
        // hostOnly and secure are folded into cookie identity by OkHttp's jar.
        // Losing them is what makes an injected cookie coexist with the site's
        // own instead of replacing it.
        assertTrue(login.hostOnly)
        assertTrue(login.secure)
        assertTrue(login.persistent)
        assertEquals(1789000000000L, login.expiresAt)

        val csrf = decoded[1]
        assertEquals("x;y,z", csrf.value)
        assertEquals("bookwalker.jp", csrf.domain)
        assertTrue(!csrf.hostOnly)
        assertTrue(!csrf.secure)
        // No expiry on the wire means a session cookie, not one that never expires.
        assertTrue(!csrf.persistent)
    }

    @Test
    fun `encode then decode is lossless`() {
        val original = listOf(loginCookie(), sessionCookie())
        val roundTripped =
            SourceCookieInjection.decodeCookies(
                SourceCookieInjection.encodeCookies(mapper, original)!!,
            )
        assertEquals(
            original.map { "${it.name}|${it.domain}|${it.path}|${it.secure}|${it.hostOnly}|${it.persistent}" },
            roundTripped.map { "${it.name}|${it.domain}|${it.path}|${it.secure}|${it.hostOnly}|${it.persistent}" },
        )
    }

    @Test
    fun `session cookies do not carry OkHttp's sentinel expiry`() {
        val encoded = SourceCookieInjection.encodeCookies(mapper, listOf(sessionCookie()))!!
        val json = String(java.util.Base64.getDecoder().decode(encoded), Charsets.UTF_8)

        // Forwarding the sentinel would turn a session cookie into one that
        // outlives the session the site intended it for.
        assertEquals(false, json.contains("expiresAt"))
    }

    @Test
    fun `no cookies means no header at all`() {
        assertNull(SourceCookieInjection.encodeCookies(mapper, emptyList()))
    }

    @Test
    fun `a malformed payload decodes to nothing instead of failing the call`() {
        assertEquals(emptyList(), SourceCookieInjection.decodeCookies("not-base64!!"))
        assertEquals(
            emptyList(),
            SourceCookieInjection.decodeCookies(
                java.util.Base64.getEncoder().encodeToString("{}".toByteArray()),
            ),
        )
    }

    @Test
    fun `entries without a name or domain are dropped`() {
        val payload =
            java.util.Base64
                .getEncoder()
                .encodeToString(
                    """[{"name":"","value":"x","domain":"a.test"},{"name":"y","value":"1","domain":""}]"""
                        .toByteArray(),
                )
        assertEquals(emptyList(), SourceCookieInjection.decodeCookies(payload))
    }

    @Test
    fun `domainOf falls back to localhost for sources without a base url`() {
        assertEquals("localhost", SourceCookieInjection.domainOf(null))
        assertEquals("localhost", SourceCookieInjection.domainOf("not a source"))
    }

    /** Host -> sidecar only; the same literal is pinned in `mihon_cookie_jar_test.dart`. */
    private val passWire =
        "W3siaG9zdCI6InJhdy50ZXN0IiwidXNlckFnZW50IjoiTW96aWxsYS81LjAgV2ViS2l0LzEifV0="

    @Test
    fun `browser passes decode, and a malformed list means none`() {
        assertEquals(
            mapOf("raw.test" to "Mozilla/5.0 WebKit/1"),
            SourceCookieInjection.decodeBrowserPasses(passWire),
        )
        assertEquals(emptyMap(), SourceCookieInjection.decodeBrowserPasses("not-base64!!"))
        assertEquals(
            emptyMap(),
            SourceCookieInjection.decodeBrowserPasses(
                java.util.Base64.getEncoder().encodeToString(
                    """[{"host":"a.test","userAgent":"bad\nvalue"},{"host":"","userAgent":"x"}]""".toByteArray(),
                ),
            ),
        )
    }

    // The jar outlives the call: a refused clearance the host dropped used to stay here,
    // go out again with the next request and be handed back to the host as good.
    @Test
    fun `a clearance the host no longer sends leaves the jar, the session stays`() {
        val network = NetworkHelper(Application())
        val clearance =
            Cookie
                .Builder()
                .name("cf_clearance")
                .value("refused")
                .domain("raw.test")
                .build()
        val session =
            Cookie
                .Builder()
                .name("session")
                .value("signed-in")
                .domain("raw.test")
                .build()
        SourceCookieInjection.applyHostSession(
            network,
            "raw.test",
            listOf(clearance, session).map { SourceCookieInjection.HostCookie(it, "WebKit/1") },
            emptyMap(),
        )
        val url = "https://raw.test/".toHttpUrl()
        assertEquals(setOf("cf_clearance", "session"), network.cookieJar.loadForRequest(url).map { it.name }.toSet())

        SourceCookieInjection.applyHostSession(network, "raw.test", emptyList(), mapOf("raw.test" to "WebKit/2"))

        assertEquals(listOf("session"), network.cookieJar.loadForRequest(url).map { it.name })
        assertEquals("WebKit/2", network.clearanceUserAgents.userAgentFor(url))
    }
}
