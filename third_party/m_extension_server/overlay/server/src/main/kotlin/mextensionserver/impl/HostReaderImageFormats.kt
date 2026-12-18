package mextensionserver.impl

/**
 * Page image formats Fushi's manga reader displays, as MIME types: exactly the
 * content types `mangaImageContentType` in `fushi/lib/src/media/manga/mihon/manga_page_provider.dart`
 * recognises (the keys of `kMangaPageExtensionByContentType`), on every platform.
 *
 * Extensions read it through `AppInfo.getSupportedImageMimeTypes()` (extensions-lib 1.5) to
 * ask a server for a format the reader can show. The desktop sidecar and the Android host
 * (`prepareAniyomiSourceApi` copies this one file into the app) both answer from here;
 * `mihon_host_reader_image_formats_guard_test.dart` keeps it equal to the Dart list.
 */
object HostReaderImageFormats {
    val mimeTypes: List<String> =
        listOf(
            "image/jpeg",
            "image/png",
            "image/gif",
            "image/webp",
            "image/avif",
        )
}
