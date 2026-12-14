package app.fushi.reader

import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * BUG-5928: the background dispatcher's catch-all classifies with the same
 * function as each method's own catch. `addNote` only catches
 * IllegalStateException, so a "collection is not available" thrown while
 * mining reached Dart as the generic code and skipped the localized hint.
 */
class AnkiChannelHandlerErrorCodeTest {
    @Test
    fun collectionUnavailableIsClassifiedForAnyThrowable() {
        assertEquals(
            "ANKI_COLLECTION_UNAVAILABLE",
            AnkiChannelHandler.providerErrorCode(
                IllegalArgumentException("Collection is not available"),
            ),
        )
        assertEquals(
            "ANKI_COLLECTION_UNAVAILABLE",
            AnkiChannelHandler.providerErrorCode(
                RuntimeException("collection is not available"),
            ),
        )
        assertEquals(
            "ANKI_COLLECTION_UNAVAILABLE",
            AnkiChannelHandler.providerErrorCode(
                IllegalStateException("AnkiDroid storage is not configured"),
            ),
        )
    }

    @Test
    fun otherFailuresKeepTheGenericCode() {
        assertEquals(
            "ANKI_PROVIDER_ERROR",
            AnkiChannelHandler.providerErrorCode(NullPointerException()),
        )
        assertEquals(
            "ANKI_PROVIDER_ERROR",
            AnkiChannelHandler.providerErrorCode(IllegalStateException("boom")),
        )
    }
}
