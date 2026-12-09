package app.fushi.reader.widgets

/**
 * Every fixed `fushi://widget/...` deep link the Android widgets open, in one place. Links that
 * carry data (`continue`, `server`) are built by Dart and arrive in the snapshot. The app parses
 * them in `lib/src/platform/widget_links.dart` (`WidgetLink.tryParse`);
 * test/platform/home_widgets/widget_native_text_guard_test.dart fails when one of these has no
 * handler there or when a widget spells a link out instead of using this object.
 */
internal object WidgetLinks {
    const val OPEN = "fushi://widget/open"
    const val SRS = "fushi://widget/srs"
    const val STATS = "fushi://widget/stats"
    const val VOCAB = "fushi://widget/vocab"
    const val DOWNLOADS = "fushi://widget/downloads"
    const val SETTINGS_CARDS = "fushi://widget/settings/cards"
    const val SETTINGS_WIDGETS = "fushi://widget/settings/widgets"
    const val TAB_BOOKS = "fushi://widget/tab/books"
    const val TAB_VIDEO = "fushi://widget/tab/video"
    const val TAB_MUSIC = "fushi://widget/tab/music"
    const val TAB_DICTIONARIES = "fushi://widget/tab/dictionaries"
}
