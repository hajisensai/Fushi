package eu.kanade.tachiyomi.network.interceptor

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import okhttp3.Cookie
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Response

const val CLOUDFLARE_CLEARANCE_COOKIE = "cf_clearance"

/**
 * The User-Agent of the browser that earned each `cf_clearance` the host injected.
 *
 * Cloudflare only honours a clearance together with the User-Agent it was issued to, and
 * a browser cannot earn a working one while claiming to be another engine (WebKit posing
 * as Chrome is handed a clearance that is refused on the next request, BUG-6371). So the
 * browser verifies as itself and the requests carrying its clearance follow.
 */
class ClearanceUserAgents {
    private val byDomain = LinkedHashMap<String, Pair<Cookie, String>>()

    /** Records who earned [cookie]; `null` when the host does not know. */
    @Synchronized
    fun bind(
        cookie: Cookie,
        userAgent: String?,
    ) {
        if (cookie.name != CLOUDFLARE_CLEARANCE_COOKIE) return
        if (userAgent == null) {
            byDomain.remove(cookie.domain)
        } else {
            byDomain[cookie.domain] = cookie to userAgent
        }
    }

    /** The User-Agent a request to [url] must use, or `null` when it may keep its own. */
    @Synchronized
    fun userAgentFor(url: HttpUrl): String? =
        byDomain.values
            .firstOrNull { (cookie, _) ->
                cookie.matches(url) && cookie.expiresAt > System.currentTimeMillis()
            }?.second
}

/**
 * Overrides the source's own User-Agent on requests that carry a browser's clearance.
 *
 * An application interceptor on the shared client, not a network one: extensions derive
 * their other browser headers (client hints, header order) from the User-Agent they see
 * further down the chain, and those have to describe the same browser.
 */
class ClearanceUserAgentInterceptor(
    private val userAgents: ClearanceUserAgents,
) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val userAgent = userAgents.userAgentFor(request.url) ?: return chain.proceed(request)
        return chain.proceed(request.newBuilder().header("User-Agent", userAgent).build())
    }
}
