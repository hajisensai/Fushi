package mextensionserver.impl

import java.io.IOException
import java.io.InputStream

/**
 * Ends this process when the host that started it is gone.
 *
 * The host keeps the write end of our stdin open and never writes to it. The OS
 * closes that end however the host goes away (normal exit, crash, force quit), so
 * end-of-stream here means nobody can use or stop this process any more. Without
 * it a sidecar on macOS / Linux outlives the app as an orphan; Windows has a Job
 * Object doing the same from the outside.
 *
 * Only armed when the host says it holds the pipe ([ENV]): a manual run or the
 * smoke test may have stdin closed or redirected from the start.
 */
object HostLifeline {
    const val ENV = "FUSHI_MIHON_STDIN_LIFELINE"

    /** `halt`, not `exit`: shutdown hooks may wait for the very requests that are stuck. */
    fun installFromEnvironment() {
        if (System.getenv(ENV) == "1") watch(System.`in`) { Runtime.getRuntime().halt(0) }
    }

    fun watch(
        input: InputStream,
        onHostGone: () -> Unit,
    ): Thread =
        Thread(
            {
                try {
                    while (input.read() >= 0) {
                        // The host sends nothing; stray bytes carry no meaning.
                    }
                } catch (_: IOException) {
                    // A broken pipe is the same news as end-of-stream.
                }
                onHostGone()
            },
            "Fushi host lifeline",
        ).apply {
            isDaemon = true
            start()
        }
}
