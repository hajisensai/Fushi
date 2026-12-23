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
 * The User-Agent of the browser each site let through, as the host last reported it.
 *
 * Cloudflare only honours a clearance together with the User-Agent it was issued to, and
 * a browser cannot earn a working one while claiming to be another engine (WebKit posing
 * as Chrome is handed a clearance that is refused on the next request, BUG-6386). So the
 * browser verifies as itself and the requests to that site follow.
 *
 * A site may also let the browser in without issuing a clearance at all, because its rule
 * only objected to the source's User-Agent. There is no cookie to hang the User-Agent on
 * then, so such a host is listed on its own (a "pass"); without it the retry would go out
 * unchanged and be refused again, forever.
 */
class ClearanceUserAgents {
    private val clearances = mutableListOf<Pair<Cookie, String>>()
    private val passes = mutableMapOf<String, String>()

    /**
     * Makes [clearances] and [passes] everything known about [site].
     *
     * A clearance whose User-Agent the host does not know (`null`) sets no override.
     */
    @Synchronized
    fun replaceForSite(
        site: String,
        clearances: List<Pair<Cookie, String?>>,
        passes: Map<String, String>,
    ) {
        this.clearances.removeAll { (cookie, _) ->
            isStaleClearance(cookie, site, passes.keys) ||
                clearances.any { (fresh, _) -> fresh.domain == cookie.domain }
        }
        clearances.forEach { (cookie, userAgent) ->
            if (cookie.name == CLOUDFLARE_CLEARANCE_COOKIE && userAgent != null) {
                this.clearances.add(cookie to userAgent)
            }
        }
        this.passes.keys.removeAll { isSameSite(site, it) }
        this.passes.putAll(passes)
    }

    /** The User-Agent a request to [url] must use, or `null` when it may keep its own. */
    @Synchronized
    fun userAgentFor(url: HttpUrl): String? =
        clearances
            .firstOrNull { (cookie, _) ->
                cookie.matches(url) && cookie.expiresAt > System.currentTimeMillis()
            }?.second ?: passes[url.host]

    companion object {
        /**
         * Whether [cookie] is a clearance the host's report for [site] supersedes: one of
         * the site's own, or one covering a host that was let through without any.
         */
        fun isStaleClearance(
            cookie: Cookie,
            site: String,
            passedHosts: Set<String>,
        ): Boolean =
            cookie.name == CLOUDFLARE_CLEARANCE_COOKIE &&
                (isSameSite(site, cookie.domain) || passedHosts.any { covers(cookie.domain, it) })

        /** Same rule as the host's `cookiesForSite`: either one covers the other. */
        private fun isSameSite(
            site: String,
            domain: String,
        ): Boolean = covers(site, domain) || covers(domain, site)

        private fun covers(
            domain: String,
            host: String,
        ): Boolean = host.equals(domain, ignoreCase = true) || host.endsWith(".$domain", ignoreCase = true)
    }
}

/**
 * Overrides the source's own User-Agent on requests to a site a browser was let into.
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
