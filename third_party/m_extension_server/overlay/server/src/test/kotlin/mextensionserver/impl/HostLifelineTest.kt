package mextensionserver.impl

import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class HostLifelineTest {
    @Test
    fun `fires only when the host closes its end`() {
        val host = PipedOutputStream()
        val gone = CountDownLatch(1)
        HostLifeline.watch(PipedInputStream(host)) { gone.countDown() }

        host.write(1)
        host.flush()
        assertFalse(gone.await(300, TimeUnit.MILLISECONDS), "host is still alive")

        host.close()
        assertTrue(gone.await(5, TimeUnit.SECONDS), "host is gone")
    }
}
