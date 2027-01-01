package mextensionserver.model

/**
 * The login session the host wants this call to run with (BUG-2425, BUG-7057).
 *
 * It travels in the JSON body because its size is the site's to decide: a
 * signed-in site easily keeps more cookies than NanoHTTPD's fixed 8 KB buffer
 * for the request line plus all headers, and past that every call fails before
 * any handler runs.
 *
 * Both fields are base64(UTF-8 JSON array), the codec of `X-Fushi-Set-Cookie`,
 * so one codec serves both directions; see `SourceCookieInjection`.
 */
data class HostSession(
    /** Every cookie of the source's site, each with its own domain and attributes. */
    val cookies: String? = null,
    /**
     * `{host, userAgent}` of the hosts that let the host's browser through
     * without issuing a `cf_clearance` (BUG-6386). A clearance carries its
     * User-Agent on the cookie; here the User-Agent *is* the whole credential.
     */
    val browserPasses: String? = null,
)
