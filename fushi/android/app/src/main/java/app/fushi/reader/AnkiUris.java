package app.fushi.reader;

import android.net.Uri;

import com.ichi2.anki.FlashCardsContract;

import java.util.Objects;

/**
 * 面向 AnkiDroid / 并行版 / kuma3 Anki flashcards ContentProvider 的**唯一** URI 构造口。
 *
 * <p>上游 AAR 的 {@link FlashCardsContract} 把主包 authority 编成了常量；凡是直接交
 * 给 {@code ContentResolver} 的 URI 全部经由本类按 {@link AnkiDroidTarget} 绑定
 * authority，避免某条读写路径漏掉 {@code rebase} 而静默落回官方主包（或双装同 ID 时
 * 误改另一份收藏）。
 */
public final class AnkiUris {

    private AnkiUris() {}

    public static Uri notes(AnkiDroidTarget target) {
        return Objects.requireNonNull(target, "target")
            .rebase(FlashCardsContract.Note.CONTENT_URI);
    }

    public static Uri notesV2(AnkiDroidTarget target) {
        return Objects.requireNonNull(target, "target")
            .rebase(FlashCardsContract.Note.CONTENT_URI_V2);
    }

    public static Uri note(AnkiDroidTarget target, long noteId) {
        return Uri.withAppendedPath(notes(target), Long.toString(noteId));
    }

    public static Uri noteCards(AnkiDroidTarget target, long noteId) {
        return Uri.withAppendedPath(note(target, noteId), "cards");
    }

    public static Uri noteCard(AnkiDroidTarget target, long noteId, String cardOrd) {
        return Uri.withAppendedPath(noteCards(target, noteId), cardOrd);
    }

    public static Uri models(AnkiDroidTarget target) {
        return Objects.requireNonNull(target, "target")
            .rebase(FlashCardsContract.Model.CONTENT_URI);
    }

    public static Uri model(AnkiDroidTarget target, long modelId) {
        return Uri.withAppendedPath(models(target), Long.toString(modelId));
    }

    public static Uri modelTemplates(AnkiDroidTarget target, long modelId) {
        return Uri.withAppendedPath(model(target, modelId), "templates");
    }

    public static Uri modelTemplate(AnkiDroidTarget target, long modelId, int ord) {
        return Uri.withAppendedPath(modelTemplates(target, modelId), Integer.toString(ord));
    }

    public static Uri decks(AnkiDroidTarget target) {
        return Objects.requireNonNull(target, "target")
            .rebase(FlashCardsContract.Deck.CONTENT_ALL_URI);
    }

    /** 已知包名时的卡组列表 URI（供桌面小组件在持有 Dart 传入包名提示时使用）。 */
    public static Uri decksForPackage(String packageName) {
        return FlashCardsContract.Deck.CONTENT_ALL_URI.buildUpon()
            .authority(AnkiDroidTarget.authorityFor(
                Objects.requireNonNull(packageName, "packageName")))
            .build();
    }

    public static Uri media(AnkiDroidTarget target) {
        return Objects.requireNonNull(target, "target")
            .rebase(FlashCardsContract.AnkiMedia.CONTENT_URI);
    }
}
