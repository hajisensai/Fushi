package mextensionserver.controller

import android.app.Application
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import fi.iki.elonen.NanoHTTPD
import mextensionserver.impl.HostPreferenceSnapshot
import mextensionserver.impl.MExtensionServerLoader
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get

class SourceDataHandler {
    private val mapper = jacksonObjectMapper()

    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response =
        try {
            val request = mapper.readValue(BridgeRequests.readJson(session), SourceDataRequest::class.java)
            val sourceId = request.sourceId.toLong()
            MExtensionServerLoader.withoutInvocations {
                val application = Injekt.get<Application>()
                HostPreferenceSnapshot.clearById(sourceId) { application.getSharedPreferences(it, 0) }
            }
            // Cookies are owned by the Dart host, which clears the matching
            // origin and retires this session. Never wipe other sites here.
            NanoHTTPD.newFixedLengthResponse(
                NanoHTTPD.Response.Status.OK,
                "application/json",
                """{"ok":true}""",
            )
        } catch (error: RequestBodyException) {
            with(BridgeRequests) { error.toResponse() }
        } catch (error: Throwable) {
            NanoHTTPD.newFixedLengthResponse(
                NanoHTTPD.Response.Status.INTERNAL_ERROR,
                "application/json",
                mapper.writeValueAsString(mapOf("error" to (error.message ?: "Clear failed"))),
            )
        }

    private data class SourceDataRequest(val sourceId: String)
}
