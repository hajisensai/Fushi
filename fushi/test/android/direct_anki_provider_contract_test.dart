import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-5928: runs the production [DirectAnkiProvider] (the path used for
/// parallel AnkiDroid builds and the kuma3 fork) on the JVM against a fake
/// flashcards provider that reproduces the real `CardContentProvider`
/// semantics (AnkiDroid `provider/CardContentProvider.kt`, identical in
/// Pedrubik2000/kuma3-anki-app):
///
/// * single-note `insert` on `notes` ignores the `deckId` query parameter and
///   files every card under the note type's own deck (only `bulkInsert` reads
///   that parameter);
/// * `update` on `notes/<nid>/cards/<ord>` with `deck_id` moves that card;
/// * `models/<id>` for an unknown id throws (`notetypes.get(id)!!`).
///
/// The upstream AAR's `AddContentApi` (the main-package path) inserts the note
/// and then moves each card; the hand-written copy must behave the same.
/// `FlashCardsContract` is a fixture whose constants are copied verbatim from
/// `Anki-Android-2.17alpha14` (the AAR the app compiles against).
void main() {
  const String javaRoot = 'android/app/src/main/java/app/fushi/reader';
  late Directory sandbox;

  String jdkTool(String name) {
    final String? javaHome = Platform.environment['JAVA_HOME'];
    if (javaHome != null) {
      final File executable = File(
        '$javaHome/bin/$name${Platform.isWindows ? '.exe' : ''}',
      );
      if (executable.existsSync()) return executable.path;
    }
    return name;
  }

  setUpAll(() async {
    sandbox = Directory.systemTemp.createTempSync('direct-anki-provider-');
    addTearDown(() => sandbox.deleteSync(recursive: true));
    final List<String> sources = <String>[];
    for (final MapEntry<String, String> fixture in _javaFixtures.entries) {
      final File source = File('${sandbox.path}/${fixture.key}');
      source.parent.createSync(recursive: true);
      source.writeAsStringSync(fixture.value);
      sources.add(source.path);
    }
    for (final String production in <String>[
      'AnkiDroidTarget.java',
      'AnkiProvider.java',
      'AnkiNote.java',
      'DirectAnkiProvider.java',
    ]) {
      sources.add(File('$javaRoot/$production').absolute.path);
    }
    final ProcessResult compile = await Process.run(jdkTool('javac'), <String>[
      '-encoding',
      'UTF-8',
      '-d',
      sandbox.path,
      ...sources,
    ]);
    expect(
      compile.exitCode,
      0,
      reason:
          'Production Java must compile: ${compile.stdout}\n'
          '${compile.stderr}',
    );
  });

  for (final String scenario in <String>[
    'add-note-files-every-card-in-chosen-deck',
    'unknown-note-type-id-reads-as-null',
    'unknown-deck-id-reads-as-null',
  ]) {
    test(scenario, () async {
      final ProcessResult result = await Process.run(jdkTool('java'), <String>[
        '-cp',
        sandbox.path,
        'app.fushi.reader.DirectProviderHarness',
        scenario,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString().trim(), 'PASS $scenario');
    });
  }
}

const Map<String, String> _javaFixtures = <String, String>{
  'android/content/Context.java': r'''
package android.content;
import android.content.pm.PackageManager;
public abstract class Context {
    public static final int MODE_PRIVATE = 0;
    private final java.util.Map<String, SharedPreferences> prefs = new java.util.HashMap<>();
    public abstract PackageManager getPackageManager();
    public abstract ContentResolver getContentResolver();
    // AnkiDroidTarget 读「Anki 应用」的指定：内存版足够（没有指定 = 自动）。
    public SharedPreferences getSharedPreferences(String name, int mode) {
        return prefs.computeIfAbsent(name, k -> new SharedPreferences());
    }
}
''',
  'android/content/SharedPreferences.java': r'''
package android.content;
import java.util.HashMap;
import java.util.Map;
public class SharedPreferences {
    private final Map<String, String> values = new HashMap<>();
    public String getString(String key, String fallback) {
        return values.containsKey(key) ? values.get(key) : fallback;
    }
    public Editor edit() { return new Editor(); }
    public class Editor {
        public Editor putString(String key, String value) { values.put(key, value); return this; }
        public Editor remove(String key) { values.remove(key); return this; }
        public void apply() {}
    }
}
''',
  'android/content/ContentResolver.java': r'''
package android.content;
import android.database.Cursor;
import android.net.Uri;
public abstract class ContentResolver {
    public abstract Cursor query(Uri uri, String[] projection, String selection,
                                 String[] selectionArgs, String sortOrder);
    public abstract Uri insert(Uri uri, ContentValues values);
    public abstract int update(Uri uri, ContentValues values, String where,
                               String[] selectionArgs);
    public abstract int delete(Uri uri, String where, String[] selectionArgs);
}
''',
  'android/content/ContentValues.java': r'''
package android.content;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
public final class ContentValues {
    private final Map<String, Object> values = new LinkedHashMap<>();
    public void put(String key, String value) { values.put(key, value); }
    public void put(String key, Long value) { values.put(key, value); }
    public void put(String key, Integer value) { values.put(key, value); }
    public boolean containsKey(String key) { return values.containsKey(key); }
    public Set<String> keySet() { return values.keySet(); }
    public String getAsString(String key) {
        final Object v = values.get(key);
        return v == null ? null : v.toString();
    }
    public Long getAsLong(String key) {
        final Object v = values.get(key);
        if (v == null) return null;
        if (v instanceof Number) return ((Number) v).longValue();
        return Long.parseLong(v.toString());
    }
}
''',
  'android/content/pm/PackageManager.java': r'''
package android.content.pm;
public abstract class PackageManager {
    public abstract ProviderInfo resolveContentProvider(String authority, int flags);
}
''',
  'android/content/pm/ProviderInfo.java': r'''
package android.content.pm;
public class ProviderInfo {}
''',
  'android/database/Cursor.java': r'''
package android.database;
public interface Cursor {
    int getColumnIndex(String columnName);
    long getLong(int columnIndex);
    int getInt(int columnIndex);
    String getString(int columnIndex);
    boolean moveToNext();
    boolean moveToFirst();
    void close();
}
''',
  'android/net/Uri.java': r'''
package android.net;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
/** Just enough of content:// URIs: authority, path segments, query. */
public final class Uri {
    private final String authority;
    private final List<String> path;
    private final Map<String, String> query;
    private Uri(String authority, List<String> path, Map<String, String> query) {
        this.authority = authority;
        this.path = Collections.unmodifiableList(new ArrayList<>(path));
        this.query = Collections.unmodifiableMap(new LinkedHashMap<>(query));
    }
    public static Uri parse(String s) {
        final String rest = s.substring("content://".length());
        final String[] parts = rest.split("/");
        final List<String> path = new ArrayList<>();
        for (int i = 1; i < parts.length; i++) {
            if (!parts[i].isEmpty()) path.add(parts[i]);
        }
        return new Uri(parts[0], path, new LinkedHashMap<>());
    }
    public static Uri withAppendedPath(Uri base, String segment) {
        final List<String> path = new ArrayList<>(base.path);
        path.add(segment);
        return new Uri(base.authority, path, base.query);
    }
    public String getAuthority() { return authority; }
    public List<String> getPathSegments() { return path; }
    public String getLastPathSegment() {
        return path.isEmpty() ? null : path.get(path.size() - 1);
    }
    public String getQueryParameter(String key) { return query.get(key); }
    public Builder buildUpon() { return new Builder(this); }
    @Override public String toString() {
        return "content://" + authority + "/" + String.join("/", path)
            + (query.isEmpty() ? "" : "?" + query);
    }
    public static final class Builder {
        private String authority;
        private final List<String> path;
        private final Map<String, String> query;
        private Builder(Uri from) {
            authority = from.authority;
            path = new ArrayList<>(from.path);
            query = new LinkedHashMap<>(from.query);
        }
        public Builder authority(String value) { authority = value; return this; }
        public Builder appendPath(String segment) { path.add(segment); return this; }
        public Builder appendQueryParameter(String key, String value) {
            query.put(key, value);
            return this;
        }
        public Uri build() { return new Uri(authority, path, query); }
    }
}
''',
  'android/text/TextUtils.java': r'''
package android.text;
import java.util.ArrayList;
import java.util.List;
public final class TextUtils {
    public static String join(CharSequence delimiter, Iterable<?> tokens) {
        final List<String> parts = new ArrayList<>();
        for (Object token : tokens) parts.add(String.valueOf(token));
        return String.join(delimiter, parts);
    }
    public static String join(CharSequence delimiter, Object[] tokens) {
        final List<String> parts = new ArrayList<>();
        for (Object token : tokens) parts.add(String.valueOf(token));
        return String.join(delimiter, parts);
    }
}
''',
  // Constants copied from Anki-Android-2.17alpha14 (javap -constants).
  'com/ichi2/anki/FlashCardsContract.java': r'''
package com.ichi2.anki;
import android.net.Uri;
public final class FlashCardsContract {
    public static final String AUTHORITY = "com.ichi2.anki.flashcards";
    public static final Uri AUTHORITY_URI = Uri.parse("content://" + AUTHORITY);
    public static final class Note {
        public static final Uri CONTENT_URI = Uri.withAppendedPath(AUTHORITY_URI, "notes");
        public static final Uri CONTENT_URI_V2 = Uri.withAppendedPath(AUTHORITY_URI, "notes_v2");
        public static final String _ID = "_id";
        public static final String MID = "mid";
        public static final String TAGS = "tags";
        public static final String FLDS = "flds";
        public static final String CSUM = "csum";
        public static final String DECK_ID_QUERY_PARAM = "deckId";
    }
    public static final class Model {
        public static final Uri CONTENT_URI = Uri.withAppendedPath(AUTHORITY_URI, "models");
        public static final String _ID = "_id";
        public static final String NAME = "name";
        public static final String FIELD_NAMES = "field_names";
        public static final String NUM_CARDS = "num_cards";
        public static final String CSS = "css";
        public static final String SORT_FIELD_INDEX = "sort_field_index";
        public static final String DECK_ID = "deck_id";
    }
    public static final class Deck {
        public static final Uri CONTENT_ALL_URI = Uri.withAppendedPath(AUTHORITY_URI, "decks");
        public static final String DECK_NAME = "deck_name";
        public static final String DECK_ID = "deck_id";
    }
    public static final class Card {
        public static final String NOTE_ID = "note_id";
        public static final String CARD_ORD = "ord";
        public static final String DECK_ID = "deck_id";
    }
    public static final class CardTemplate {
        public static final String NAME = "card_template_name";
        public static final String QUESTION_FORMAT = "question_format";
        public static final String ANSWER_FORMAT = "answer_format";
    }
}
''',
  'app/fushi/reader/DirectProviderHarness.java': r'''
package app.fushi.reader;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.net.Uri;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class DirectProviderHarness {
    static final String KUMA3 = "io.github.pedrubik2000.kuma3";
    static final long DEFAULT_DECK = 1L;
    static final long MINING_DECK = 1700L;
    static final long LAPIS = 1600L;

    /** In-memory cursor; getString on a numeric cell stringifies like MatrixCursor. */
    static final class RowsCursor implements Cursor {
        private final List<String> columns;
        private final List<Object[]> rows;
        private int position = -1;
        RowsCursor(String[] columns, List<Object[]> rows) {
            this.columns = Arrays.asList(columns);
            this.rows = rows;
        }
        public int getColumnIndex(String name) { return columns.indexOf(name); }
        public long getLong(int i) { return ((Number) rows.get(position)[i]).longValue(); }
        public int getInt(int i) { return ((Number) rows.get(position)[i]).intValue(); }
        public String getString(int i) {
            final Object v = rows.get(position)[i];
            return v == null ? null : v.toString();
        }
        public boolean moveToNext() { return ++position < rows.size(); }
        public boolean moveToFirst() { position = 0; return !rows.isEmpty(); }
        public void close() {}
    }

    /**
     * Mirrors CardContentProvider: one note type "Lapis" with two card templates
     * whose own deck is Default; single insert ignores ?deckId=.
     */
    static final class FakeCardContentProvider extends ContentResolver {
        final String authority = AnkiDroidTarget.authorityFor(KUMA3);
        final Map<Long, String> decks = new LinkedHashMap<>();
        final Map<Long, long[]> cardDecksByNote = new LinkedHashMap<>();
        long nextNoteId = 5000L;

        FakeCardContentProvider() {
            decks.put(DEFAULT_DECK, "Default");
            decks.put(MINING_DECK, "Mining");
        }

        private List<String> segments(Uri uri) {
            if (!authority.equals(uri.getAuthority())) {
                throw new IllegalStateException("wrong authority: " + uri);
            }
            return uri.getPathSegments();
        }

        @Override
        public Cursor query(Uri uri, String[] projection, String selection,
                            String[] args, String sortOrder) {
            final List<String> s = segments(uri);
            final List<Object[]> rows = new ArrayList<>();
            if (s.equals(Collections.singletonList("decks"))) {
                for (Map.Entry<Long, String> d : decks.entrySet()) {
                    rows.add(new Object[] {d.getKey(), d.getValue()});
                }
                return new RowsCursor(new String[] {"deck_id", "deck_name"}, rows);
            }
            if (s.size() == 2 && s.get(0).equals("decks")) {
                // deckDueTree().find(id)?.let { ... }: an unknown id is an empty cursor.
                final long deckId = Long.parseLong(s.get(1));
                if (decks.containsKey(deckId)) {
                    rows.add(new Object[] {deckId, decks.get(deckId)});
                }
                return new RowsCursor(new String[] {"deck_id", "deck_name"}, rows);
            }
            if (s.equals(Collections.singletonList("models"))) {
                rows.add(new Object[] {LAPIS, "Lapis", "Expression" + (char) 0x1f + "Meaning"});
                return new RowsCursor(new String[] {"_id", "name", "field_names"}, rows);
            }
            if (s.size() == 2 && s.get(0).equals("models")) {
                if (Long.parseLong(s.get(1)) != LAPIS) {
                    // notetypes.get(noteTypeId)!!
                    throw new NullPointerException("note type " + s.get(1));
                }
                rows.add(new Object[] {LAPIS, "Lapis", "Expression" + (char) 0x1f + "Meaning"});
                return new RowsCursor(new String[] {"_id", "name", "field_names"}, rows);
            }
            if (s.size() == 3 && s.get(0).equals("notes") && s.get(2).equals("cards")) {
                final long[] cards = cardDecksByNote.get(Long.parseLong(s.get(1)));
                if (cards == null) throw new IllegalArgumentException("no note " + s.get(1));
                for (int ord = 0; ord < cards.length; ord++) {
                    rows.add(new Object[] {Long.parseLong(s.get(1)), ord, cards[ord]});
                }
                return new RowsCursor(new String[] {"note_id", "ord", "deck_id"}, rows);
            }
            throw new UnsupportedOperationException("query " + uri);
        }

        @Override
        public Uri insert(Uri uri, ContentValues values) {
            final List<String> s = segments(uri);
            if (!s.equals(Collections.singletonList("notes"))) {
                throw new UnsupportedOperationException("insert " + uri);
            }
            if (values.getAsLong("mid") != LAPIS) throw new IllegalArgumentException("mid");
            // col.addNote(newNote, newNote.notetype.did): the query string is never read.
            final long noteId = nextNoteId++;
            cardDecksByNote.put(noteId, new long[] {DEFAULT_DECK, DEFAULT_DECK});
            return Uri.parse("content://" + authority + "/notes/" + noteId);
        }

        @Override
        public int update(Uri uri, ContentValues values, String where, String[] args) {
            final List<String> s = segments(uri);
            if (s.size() == 4 && s.get(0).equals("notes") && s.get(2).equals("cards")
                    && values.containsKey("deck_id")) {
                final long deckId = values.getAsLong("deck_id");
                if (!decks.containsKey(deckId)) throw new IllegalArgumentException("deck");
                cardDecksByNote.get(Long.parseLong(s.get(1)))[Integer.parseInt(s.get(3))] = deckId;
                return 1;
            }
            throw new UnsupportedOperationException("update " + uri);
        }

        @Override
        public int delete(Uri uri, String where, String[] args) {
            throw new UnsupportedOperationException("delete " + uri);
        }
    }

    static AnkiProvider providerFor(final FakeCardContentProvider fake) {
        final Context context = new Context() {
            public PackageManager getPackageManager() {
                return new PackageManager() {
                    public ProviderInfo resolveContentProvider(String authority, int flags) {
                        return fake.authority.equals(authority) ? new ProviderInfo() : null;
                    }
                };
            }
            public ContentResolver getContentResolver() { return fake; }
        };
        final AnkiDroidTarget target = AnkiDroidTarget.resolve(context);
        check(target != null && KUMA3.equals(target.packageName), "kuma3 target");
        check(!target.isMainBuild(), "kuma3 must take the direct path");
        return new DirectAnkiProvider(context, target);
    }

    static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }

    public static void main(String[] args) {
        final String scenario = args[0];
        final FakeCardContentProvider fake = new FakeCardContentProvider();
        final AnkiProvider api = providerFor(fake);
        switch (scenario) {
            case "add-note-files-every-card-in-chosen-deck": {
                final Long noteId = api.addNote(LAPIS, MINING_DECK,
                    new String[] {"猫", "cat"}, new HashSet<>(Arrays.asList("fushi")));
                check(noteId != null, "addNote returned null");
                final long[] cards = fake.cardDecksByNote.get(noteId);
                check(cards != null, "note " + noteId + " not created");
                for (int ord = 0; ord < cards.length; ord++) {
                    check(cards[ord] == MINING_DECK,
                        "card ord " + ord + " is in deck " + cards[ord]
                            + ", expected the chosen deck " + MINING_DECK);
                }
                break;
            }
            case "unknown-note-type-id-reads-as-null":
                check("Lapis".equals(api.getModelName(LAPIS)), "known note type name");
                check(api.getModelName(424242L) == null,
                    "a stale note type id must read as null, not throw");
                break;
            case "unknown-deck-id-reads-as-null":
                check("Mining".equals(api.getDeckName(MINING_DECK)), "known deck name");
                check(api.getDeckName(424242L) == null, "a stale deck id must read as null");
                break;
            default:
                throw new IllegalArgumentException(scenario);
        }
        System.out.println("PASS " + scenario);
    }
}
''',
};
