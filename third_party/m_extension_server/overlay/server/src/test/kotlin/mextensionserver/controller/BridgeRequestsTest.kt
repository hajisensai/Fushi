package mextensionserver.controller

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import fi.iki.elonen.NanoHTTPD
import mextensionserver.impl.ExtensionApkStore
import mextensionserver.model.DataBody
import mextensionserver.model.HostSession
import okhttp3.Cookie
import java.io.File
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URI
import java.security.MessageDigest
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class BridgeRequestsTest {
    private var server: NanoHTTPD? = null

    @AfterTest
    fun stop() {
        server?.stop()
    }

    private fun start(): Int {
        val started =
            object : NanoHTTPD("127.0.0.1", 0) {
                override fun serve(session: IHTTPSession): Response =
                    if (session.uri.startsWith(ApkUploadHandler.ROUTE_PREFIX)) {
                        ApkUploadHandler().serve(session)
                    } else {
                        try {
                            newFixedLengthResponse(Response.Status.OK, "application/json", BridgeRequests.readJson(session))
                        } catch (error: RequestBodyException) {
                            with(BridgeRequests) { error.toResponse() }
                        }
                    }
            }
        started.start(NanoHTTPD.SOCKET_READ_TIMEOUT, false)
        server = started
        return started.listeningPort
    }

    private fun send(
        port: Int,
        method: String,
        path: String,
        body: ByteArray,
    ): Pair<Int, String> {
        val connection =
            URI("http://127.0.0.1:$port$path").toURL().openConnection(Proxy.NO_PROXY) as HttpURLConnection
        connection.requestMethod = method
        connection.doOutput = true
        connection.setFixedLengthStreamingMode(body.size)
        connection.outputStream.use { it.write(body) }
        val code = connection.responseCode
        val text = (if (code < 400) connection.inputStream else connection.errorStream).use { String(it.readAllBytes()) }
        connection.disconnect()
        return code to text
    }

    private fun nanoTempFiles(): Set<String> =
        File(System.getProperty("java.io.tmpdir")).list { _, name -> name.startsWith("NanoHTTPD-") }?.toSet().orEmpty()

    @Test
    fun `JSON bodies are read without NanoHTTPD spooling them to temp files`() {
        val port = start()
        val before = nanoTempFiles()
        val json = """{"apkSha256":"${"a".repeat(64)}","pad":"${"x".repeat(16 * 1024)}"}"""
        repeat(20) {
            val (code, echoed) = send(port, "POST", "/dalvik", json.toByteArray())
            assertEquals(200, code)
            assertEquals(json, echoed)
        }
        // parseBody would have left one NanoHTTPD-* file per body over 1 KB (BUG-5046).
        assertEquals(emptySet(), nanoTempFiles() - before)
    }

    @Test
    fun `a login session larger than the header buffer reaches the call`() {
        val cookies =
            (0 until 40).map {
                Cookie
                    .Builder()
                    .name("c$it")
                    .value("v".repeat(300))
                    .domain("signed-in.test")
                    .build()
            }
        val mapper = jacksonObjectMapper()
        val session = HostSession(cookies = SourceCookieInjection.encodeCookies(mapper, cookies))
        val json =
            mapper.writeValueAsString(
                mapOf("apkSha256" to "a".repeat(64), "method" to "getPopularManga", "hostSession" to session),
            )

        val (code, echoed) = send(start(), "POST", "/dalvik", json.toByteArray())

        assertEquals(200, code)
        val body = mapper.readValue(echoed, DataBody::class.java)
        val received = body.hostSession?.cookies.orEmpty()
        // NanoHTTPD reads the request line and every header into one 8 KB buffer (BUG-7057).
        assertTrue(received.length > 8192)
        assertEquals(cookies.map { it.name }, SourceCookieInjection.decodeCookies(received).map { it.name })
    }

    @Test
    fun `an APK uploaded by digest is stored and a mismatching body is refused`() {
        val port = start()
        val apk = ByteArray(300_000) { (it * 7).toByte() }
        val digest = ExtensionApkStore.hex(MessageDigest.getInstance("SHA-256").digest(apk))

        val (code, _) = send(port, "PUT", "/apk/$digest", apk)
        assertEquals(200, code)
        assertContentEquals(apk, ExtensionApkStore.shared.read(digest))

        val other = "b".repeat(64)
        val (refused, _) = send(port, "PUT", "/apk/$other", apk)
        assertEquals(400, refused)
    }

    @Test
    fun `uploads must use PUT`() {
        val port = start()
        val (code, _) = send(port, "POST", "/apk/${"c".repeat(64)}", byteArrayOf(1))
        assertEquals(405, code)
    }
}
