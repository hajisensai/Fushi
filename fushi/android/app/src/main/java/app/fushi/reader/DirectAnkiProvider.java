package app.fushi.reader;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.text.TextUtils;

import com.ichi2.anki.FlashCardsContract;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 并行版 AnkiDroid（{@code com.ichi2.anki.e} 等）用的 {@link AnkiProvider}：自己驱动
 * ContentResolver，authority 来自 {@link AnkiDroidTarget}（BUG-2195）。
 *
 * <p>为什么必须自己写：上游 AAR 把 {@code content://com.ichi2.anki.flashcards} 编译
 * 成了 {@code FlashCardsContract} 的常量，{@code AddContentApi} 的每一个 URI 都由它
 * 派生，没有任何注入点（解包 {@code Anki-Android-2.17alpha14.aar} 的常量池逐一核对
 * 过）。而并行版的 authority 是 {@code ${applicationId}.flashcards}，对不上。
 *
 * <p><b>列名、path 段、query 参数全部复用 {@code FlashCardsContract} 的常量</b>——
 * 它们不带包名，是 provider 契约的一部分，与装的是哪一份无关。这里改的只有
 * authority 一处，所以「契约漂移」的风险和主包路径是同一个量级。
 */
final class DirectAnkiProvider implements AnkiProvider {

    /** Anki 用来分隔一条笔记各字段的字符（0x1f，Unit Separator）。 */
    private static final String FIELD_SEPARATOR = "\u001f";

    // 与 Anki rslib/src/text.rs (strip_html_preserving_media_filenames) 同口径：
    // 先把带 src/data 属性的媒体标签（任意属性顺序与引号形态，含 Fushi 导出的
    // <img class="gloss-image" alt="..." src="fushi_dict_1.png" width="...">）
    // 替换为 " <filename> "，再剥除注释、style/script 与 HTML 标签，解码实体后取
    // UTF-8 SHA-1 前 8 hex 位。
    private static final Pattern MEDIA_TAG_PATTERN = Pattern.compile(
        "<\\b(?:img|audio|video|object|source)\\b"
            + "(?:[^>\"']|\"[^\"]*\"|'[^']*')*?"
            + "(?<=\\s)(?:src|data)\\s*=\\s*"
            + "(?:\"([^\"]+)\"(?:[^>\"']|\"[^\"]*\"|'[^']*')*>"
            + "|'([^']+)'(?:[^>\"']|\"[^\"]*\"|'[^']*')*>"
            + "|([^\\s/>]+)(?:\\s(?:[^>\"']|\"[^\"]*\"|'[^']*')*>|/?>))",
        Pattern.CASE_INSENSITIVE | Pattern.DOTALL);
    private static final Pattern COMMENT_PATTERN =
        Pattern.compile("<!--.*?-->", Pattern.DOTALL);
    private static final Pattern STYLE_PATTERN =
        Pattern.compile("<style.*?>.*?</style>", Pattern.CASE_INSENSITIVE | Pattern.DOTALL);
    private static final Pattern SCRIPT_PATTERN =
        Pattern.compile("<script.*?>.*?</script>", Pattern.CASE_INSENSITIVE | Pattern.DOTALL);
    private static final Pattern TAG_PATTERN =
        Pattern.compile("<.*?>", Pattern.DOTALL);
    private static final Pattern HTML_ENTITY_PATTERN =
        Pattern.compile("&#?\\w+;");

    /**
     * 笔记类型行已插入，但随后某张卡片模板写入失败。携带已创建的 {@code modelId}，
     * 让调用方在用户重试时能识别并补写占位模板，而不是把半成品当「已存在」误报成功。
     */
    static final class IncompleteNoteTypeException extends IllegalStateException {
        final long modelId;

        IncompleteNoteTypeException(long modelId, String message, Throwable cause) {
            super(message, cause);
            this.modelId = modelId;
        }
    }

    private final ContentResolver resolver;
    private final AnkiDroidTarget target;

    DirectAnkiProvider(Context context, AnkiDroidTarget target) {
        this.resolver = context.getContentResolver();
        this.target = target;
    }

    // ── URI（全部经集中入口 AnkiUris 绑定当前 target authority）───────────

    private Uri notes() {
        return AnkiUris.notes(target);
    }

    private Uri notesV2() {
        return AnkiUris.notesV2(target);
    }

    private Uri note(long noteId) {
        return AnkiUris.note(target, noteId);
    }

    private Uri models() {
        return AnkiUris.models(target);
    }

    private Uri model(long modelId) {
        return AnkiUris.model(target, modelId);
    }

    private Uri decks() {
        return AnkiUris.decks(target);
    }

    // ── 卡组 ───────────────────────────────────────────────────────────

    @Override
    public Map<Long, String> getDeckList() {
        final Map<Long, String> result = new LinkedHashMap<>();
        final Cursor cursor = resolver.query(decks(), null, null, null, null);
        if (cursor == null) return result;
        try {
            final int idIdx = cursor.getColumnIndex(FlashCardsContract.Deck.DECK_ID);
            final int nameIdx = cursor.getColumnIndex(FlashCardsContract.Deck.DECK_NAME);
            if (idIdx < 0 || nameIdx < 0) return result;
            while (cursor.moveToNext()) {
                result.put(cursor.getLong(idIdx), cursor.getString(nameIdx));
            }
        } finally {
            cursor.close();
        }
        return result;
    }

    /**
     * 与 AAR 一样从卡组列表里查，不存在返回 {@code null}。不走 {@code decks/<id>}：
     * 契约是「不存在返回 null」（{@link AnkiDroidHelper#findDeckIdByName} 靠它判
     * 改名后的旧 id 是否还在），单查一个 id 的行为由 provider 实现决定。
     */
    @Override
    public String getDeckName(long deckId) {
        return getDeckList().get(deckId);
    }

    @Override
    public Long addNewDeck(String deckName) {
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Deck.DECK_NAME, deckName);
        final Uri inserted = resolver.insert(decks(), values);
        return lastPathAsLong(inserted);
    }

    // ── 笔记类型 ───────────────────────────────────────────────────────

    @Override
    public Map<Long, String> getModelList(int minNumFields) {
        final Map<Long, String> result = new LinkedHashMap<>();
        final Cursor cursor = resolver.query(models(), null, null, null, null);
        if (cursor == null) return result;
        try {
            final int idIdx = cursor.getColumnIndex(FlashCardsContract.Model._ID);
            final int nameIdx = cursor.getColumnIndex(FlashCardsContract.Model.NAME);
            final int fieldsIdx =
                cursor.getColumnIndex(FlashCardsContract.Model.FIELD_NAMES);
            if (idIdx < 0 || nameIdx < 0) return result;
            while (cursor.moveToNext()) {
                if (minNumFields > 0 && fieldsIdx >= 0) {
                    final String[] names = splitFields(cursor.getString(fieldsIdx));
                    if (names.length < minNumFields) continue;
                }
                result.put(cursor.getLong(idIdx), cursor.getString(nameIdx));
            }
        } finally {
            cursor.close();
        }
        return result;
    }

    /**
     * 与 AAR 一样从笔记类型列表里查，不存在返回 {@code null}。不走
     * {@code models/<id>}：provider 对不存在的 id 直接抛
     * （{@code notetypes.get(id)!!}），而 {@link AnkiDroidHelper#findModelIdByName}
     * 正是靠「null = 旧 id 已失效」退回按名字找。
     */
    @Override
    public String getModelName(long modelId) {
        return getModelList(0).get(modelId);
    }

    @Override
    public String[] getFieldList(long modelId) {
        final Cursor cursor = resolver.query(model(modelId), null, null, null, null);
        if (cursor == null) return null;
        try {
            final int fieldsIdx =
                cursor.getColumnIndex(FlashCardsContract.Model.FIELD_NAMES);
            if (fieldsIdx < 0 || !cursor.moveToFirst()) return null;
            return splitFields(cursor.getString(fieldsIdx));
        } finally {
            cursor.close();
        }
    }

    @Override
    public Long addNewCustomModel(String name, String[] fields, String[] cards,
                                  String[] qfmt, String[] afmt, String css,
                                  Long deckId, Integer sortFieldIndex) {
        if (cards == null || qfmt == null || afmt == null
            || cards.length != qfmt.length || cards.length != afmt.length) {
            throw new IllegalArgumentException(
                "cards, qfmt, and afmt arrays must all be same length");
        }
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Model.NAME, name);
        values.put(FlashCardsContract.Model.FIELD_NAMES, joinFields(fields));
        values.put(FlashCardsContract.Model.NUM_CARDS, cards.length);
        if (css != null) values.put(FlashCardsContract.Model.CSS, css);
        if (deckId != null) values.put(FlashCardsContract.Model.DECK_ID, deckId);
        if (sortFieldIndex != null) {
            values.put(FlashCardsContract.Model.SORT_FIELD_INDEX, sortFieldIndex);
        }
        final Long modelId = lastPathAsLong(resolver.insert(models(), values));
        if (modelId == null) return null;

        // 模板逐张写：`models/<mid>/templates/<ord>`。笔记类型建出来时模板是占位的，
        // 不写这一步卡片正反面就是空的；任何一张写失败（返回 <=0 或抛异常）都要显式
        // 报错并带上已建的 modelId，供重试路径补写模板而非把半成品误判成「已存在」。
        for (int ord = 0; ord < cards.length; ord++) {
            final ContentValues template = new ContentValues();
            template.put(FlashCardsContract.CardTemplate.NAME, cards[ord]);
            template.put(FlashCardsContract.CardTemplate.QUESTION_FORMAT, qfmt[ord]);
            template.put(FlashCardsContract.CardTemplate.ANSWER_FORMAT, afmt[ord]);
            final int updated;
            try {
                updated = resolver.update(
                    AnkiUris.modelTemplate(target, modelId, ord),
                    template, null, null);
            } catch (RuntimeException e) {
                throw new IncompleteNoteTypeException(
                    modelId,
                    "AnkiDroid created note type " + modelId
                        + " but failed to update template " + ord + ": " + e.getMessage(),
                    e);
            }
            if (updated <= 0) {
                throw new IncompleteNoteTypeException(
                    modelId,
                    "AnkiDroid created note type " + modelId
                        + " but failed to update template " + ord,
                    null);
            }
        }
        return modelId;
    }

    // ── 笔记 ───────────────────────────────────────────────────────────

    /**
     * 与上游 AAR 的 {@code AddContentApi.addNote} 同一套两步：先插笔记，再把它生成的
     * 每张卡逐张改到目标卡组（{@code notes/<nid>/cards/<ord>} 上 update
     * {@code deck_id}）。
     *
     * <p>BUG：这里曾把卡组当 {@code ?deckId=} query 参数挂在单条 insert 上。provider
     * 只在 {@code bulkInsert} 里读这个参数（AnkiDroid 与 kuma3 的
     * {@code CardContentProvider} 都是），单条 insert 一律
     * {@code col.addNote(note, notetype.did)}——卡全落进笔记类型的默认卡组（通常是
     * Default），用户选的卡组被静默丢掉。
     *
     * <p>卡查不出来时返回 {@code null}，与 AAR 一致：笔记已建但没法放进目标卡组，
     * 不能报成功。
     */
    @Override
    public Long addNote(long modelId, long deckId, String[] fields, Set<String> tags) {
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Note.MID, modelId);
        values.put(FlashCardsContract.Note.FLDS, joinFields(fields));
        if (tags != null && !tags.isEmpty()) {
            values.put(FlashCardsContract.Note.TAGS, TextUtils.join(" ", tags));
        }
        final Long noteId = lastPathAsLong(resolver.insert(notes(), values));
        if (noteId == null) return null;
        moveNoteCardsToDeck(noteId, deckId);
        return noteId;
    }

    /**
     * 把一条已创建笔记的全部卡改到 {@code deckId}。
     *
     * <p>只投影 {@code CARD_ORD}，避免 provider 在 {@code notes/<nid>/cards} 上触发多余的
     * 正反面模板渲染。若查不到卡、一张卡都没生成、或任意一张卡的 {@code update} 返回
     * {@code <= 0}，显式抛出带 {@code noteId} 与阶段信息的 {@link IllegalStateException}：
     * 笔记此时已经落库，绝不能静默返回成功或吞掉失败原因。
     */
    private void moveNoteCardsToDeck(long noteId, long deckId) {
        final Uri cards = AnkiUris.noteCards(target, noteId);
        final Cursor cursor;
        try {
            cursor = resolver.query(
                cards,
                new String[] { FlashCardsContract.Card.CARD_ORD },
                null, null, null);
        } catch (RuntimeException e) {
            throw new IllegalStateException(
                "AnkiDroid created note " + noteId
                    + " but failed to query its cards to move to deck " + deckId
                    + ": " + e.getMessage(),
                e);
        }
        if (cursor == null) {
            throw new IllegalStateException(
                "AnkiDroid created note " + noteId
                    + " but could not query its cards to move to deck " + deckId);
        }
        int moved = 0;
        try {
            final int ordIdx = cursor.getColumnIndex(FlashCardsContract.Card.CARD_ORD);
            if (ordIdx < 0) {
                throw new IllegalStateException(
                    "AnkiDroid created note " + noteId
                        + " but card cursor omitted ord column when moving to deck " + deckId);
            }
            while (cursor.moveToNext()) {
                final String ord = cursor.getString(ordIdx);
                if (ord == null || ord.isEmpty()) {
                    throw new IllegalStateException(
                        "AnkiDroid created note " + noteId
                            + " but card cursor returned an empty ord when moving to deck " + deckId);
                }
                final ContentValues move = new ContentValues();
                move.put(FlashCardsContract.Card.DECK_ID, deckId);
                final int updated;
                try {
                    updated = resolver.update(
                        AnkiUris.noteCard(target, noteId, ord),
                        move, null, null);
                } catch (RuntimeException e) {
                    throw new IllegalStateException(
                        "AnkiDroid created note " + noteId
                            + " but failed to move card " + ord + " to deck " + deckId
                            + ": " + e.getMessage(),
                        e);
                }
                if (updated <= 0) {
                    throw new IllegalStateException(
                        "AnkiDroid created note " + noteId
                            + " but failed to move card " + ord + " to deck " + deckId);
                }
                moved++;
            }
        } finally {
            cursor.close();
        }
        if (moved == 0) {
            throw new IllegalStateException(
                "AnkiDroid created note " + noteId
                    + " but found no cards to move to deck " + deckId);
        }
    }

    @Override
    public AnkiNote getNote(long noteId) {
        final Cursor cursor = resolver.query(note(noteId), null, null, null, null);
        if (cursor == null) return null;
        try {
            if (!cursor.moveToFirst()) return null;
            return readNote(cursor, noteId);
        } finally {
            cursor.close();
        }
    }

    @Override
    public boolean updateNoteFields(long noteId, String[] fields) {
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Note.FLDS, joinFields(fields));
        return resolver.update(note(noteId), values, null, null) > 0;
    }

    @Override
    public boolean deleteNote(long noteId) {
        return resolver.delete(note(noteId), null, null) > 0;
    }

    @Override
    public boolean updateNoteTags(long noteId, Set<String> tags) {
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Note.TAGS,
            tags == null ? "" : TextUtils.join(" ", tags));
        return resolver.update(note(noteId), values, null, null) > 0;
    }

    /**
     * 查重走 {@code notes_v2} 的 {@code mid=? and csum in (?)}——与上游 AAR 的
     * spec-2 实现同一条路（它的格式串 {@code "%s=%d and %s in (%s)"} 就在 AAR 的
     * 常量池里）。csum 只是个哈希桶，命中后仍必须逐条比首字段，这一点也与上游一致。
     *
     * <p>算不出 csum（理论上不会发生，SHA-1 是 JDK 必备算法）时返回 {@code null}
     * 而不是空列表：调用方据此把「查不了」与「没有重复」分开，否则会静默造重复卡。
     */
    @Override
    public List<AnkiNote> findDuplicateNotes(long modelId, String key) {
        final Long checksum = fieldChecksum(key);
        if (checksum == null) return null;
        final String normalizedKey = normalizeNfc(key);
        final String selection = String.format(
            Locale.US, "%s=%d and %s in (%d)",
            FlashCardsContract.Note.MID, modelId,
            FlashCardsContract.Note.CSUM, checksum);
        final Cursor cursor = resolver.query(notesV2(), null, selection, null, null);
        if (cursor == null) return null;
        final List<AnkiNote> matches = new ArrayList<>();
        try {
            while (cursor.moveToNext()) {
                final AnkiNote candidate = readNote(cursor, -1L);
                if (candidate == null) continue;
                final String[] noteFields = candidate.getFields();
                if (noteFields.length > 0
                        && normalizedKey.equals(normalizeNfc(noteFields[0]))) {
                    matches.add(candidate);
                }
            }
        } finally {
            cursor.close();
        }
        return matches;
    }

    // ── 工具 ───────────────────────────────────────────────────────────

    private static AnkiNote readNote(Cursor cursor, long fallbackId) {
        final int idIdx = cursor.getColumnIndex(FlashCardsContract.Note._ID);
        final int fldsIdx = cursor.getColumnIndex(FlashCardsContract.Note.FLDS);
        final int tagsIdx = cursor.getColumnIndex(FlashCardsContract.Note.TAGS);
        final long id = idIdx >= 0 ? cursor.getLong(idIdx) : fallbackId;
        if (id < 0) return null;
        final String[] fields =
            fldsIdx >= 0 ? splitFields(cursor.getString(fldsIdx)) : new String[0];
        Set<String> tags = Collections.emptySet();
        if (tagsIdx >= 0) {
            final String raw = cursor.getString(tagsIdx);
            if (raw != null && !raw.trim().isEmpty()) {
                tags = new HashSet<>(Arrays.asList(raw.trim().split("\\s+")));
            }
        }
        return new AnkiNote(id, fields, tags);
    }

    private static String[] splitFields(String flds) {
        if (flds == null) return new String[0];
        return flds.split(FIELD_SEPARATOR, -1);
    }

    private static String joinFields(String[] fields) {
        if (fields == null) return "";
        return TextUtils.join(FIELD_SEPARATOR, fields);
    }

    private static Long lastPathAsLong(Uri uri) {
        if (uri == null) return null;
        final String last = uri.getLastPathSegment();
        if (last == null) return null;
        try {
            return Long.parseLong(last);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    /**
     * Anki 的字段校验和：NFC 规范化并剥除 HTML / 媒体标签与实体后，取 UTF-8 SHA-1 前
     * 8 个 hex 字符的无符号整数值（与 libanki {@code field_checksum} 同口径）。
     */
    static Long fieldChecksum(String field) {
        if (field == null) return null;
        try {
            final String stripped = stripHtmlMedia(normalizeNfc(field));
            final MessageDigest digest = MessageDigest.getInstance("SHA-1");
            final byte[] hash = digest.digest(stripped.getBytes(StandardCharsets.UTF_8));
            if (hash.length < 4) return null;
            return ((hash[0] & 0xFFL) << 24)
                | ((hash[1] & 0xFFL) << 16)
                | ((hash[2] & 0xFFL) << 8)
                | (hash[3] & 0xFFL);
        } catch (NoSuchAlgorithmException e) {
            return null;
        }
    }

    static String normalizeNfc(String value) {
        if (value == null) return "";
        return Normalizer.isNormalized(value, Normalizer.Form.NFC)
            ? value
            : Normalizer.normalize(value, Normalizer.Form.NFC);
    }

    private static String stripHtmlMedia(String s) {
        final Matcher media = MEDIA_TAG_PATTERN.matcher(s);
        final StringBuffer withMedia = new StringBuffer();
        while (media.find()) {
            String fname = media.group(1);
            if (fname == null) fname = media.group(2);
            if (fname == null) fname = media.group(3);
            media.appendReplacement(
                withMedia,
                Matcher.quoteReplacement(" " + (fname == null ? "" : fname) + " "));
        }
        media.appendTail(withMedia);
        String stripped = COMMENT_PATTERN.matcher(withMedia.toString()).replaceAll("");
        stripped = STYLE_PATTERN.matcher(stripped).replaceAll("");
        stripped = SCRIPT_PATTERN.matcher(stripped).replaceAll("");
        stripped = TAG_PATTERN.matcher(stripped).replaceAll("");
        return decodeHtmlEntities(stripped);
    }

    private static String decodeHtmlEntities(String s) {
        final String withoutNbsp = s.replace("&nbsp;", " ");
        final Matcher matcher = HTML_ENTITY_PATTERN.matcher(withoutNbsp);
        final StringBuffer out = new StringBuffer();
        while (matcher.find()) {
            final String entity = matcher.group();
            final String decoded;
            switch (entity) {
                case "&amp;":
                    decoded = "&";
                    break;
                case "&lt;":
                    decoded = "<";
                    break;
                case "&gt;":
                    decoded = ">";
                    break;
                case "&quot;":
                    decoded = "\"";
                    break;
                case "&#39;":
                case "&apos;":
                    decoded = "'";
                    break;
                default:
                    decoded = decodeNumericEntity(entity);
                    break;
            }
            matcher.appendReplacement(out, Matcher.quoteReplacement(decoded));
        }
        matcher.appendTail(out);
        return out.toString();
    }

    private static String decodeNumericEntity(String entity) {
        if (!entity.startsWith("&#") || !entity.endsWith(";")) return entity;
        final String body = entity.substring(2, entity.length() - 1);
        if (body.isEmpty()) return entity;
        try {
            final int codePoint;
            if (body.charAt(0) == 'x' || body.charAt(0) == 'X') {
                if (body.length() == 1) return entity;
                codePoint = Integer.parseInt(body.substring(1), 16);
            } else {
                codePoint = Integer.parseInt(body, 10);
            }
            if (!Character.isValidCodePoint(codePoint)) return entity;
            return new String(Character.toChars(codePoint));
        } catch (NumberFormatException e) {
            return entity;
        }
    }
}
