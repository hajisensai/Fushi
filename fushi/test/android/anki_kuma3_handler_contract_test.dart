import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Compiles and executes the real production Android Anki stack on the JVM:
/// `AnkiDroidTarget`, `AnkiUris`, `AnkiTargetStateProvider`, `AnkiTargetAccess`,
/// `DirectAnkiProvider`, `AddContentApiProvider`, `AnkiProviders`,
/// `AnkiDroidHelper`, and `AnkiChannelHandler`.
///
/// Covers:
/// * Dual-database same-ID isolation (official `com.ichi2.anki` + `kuma3` or
///   `com.ichi2.anki.debug` sharing identical note/model/deck IDs: every read,
///   update, note-type edit, media insert, source lookup, and deep link routes
///   100% to the selected target with zero hits to official AnkiDroid);
/// * Spec-2 empty note type `listFirstFields` via `/notes_v2` (returning `[]`
///   instead of throwing on `/notes`'s null cursor) + spec-1 fallback;
/// * Cross-process `AnkiTargetAccess` + `AnkiTargetStateProvider` sync between
///   main process and auxiliary (`:popup` / `:second_screen`) processes, plus
///   explicit failure on IPC errors;
/// * Permission request & callback contract (dedicated request code, locked
///   permission identity, empty/cancelled callbacks never misclassified as
///   permanently denied, missing/mismatched `PermissionInfo` / `ProviderInfo` /
///   undeclared manifest permission returning `unavailable`, and exception cleanup);
/// * Null guards (`checkForDuplicates` null response, `addNote` null deck id)
///   and `"storage is not configured"` error classification.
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
    sandbox = Directory.systemTemp.createTempSync('anki-kuma3-handler-');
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
      'AnkiUris.java',
      'AnkiTargetStateProvider.java',
      'AnkiTargetAccess.java',
      'AnkiProvider.java',
      'AnkiNote.java',
      'DirectAnkiProvider.java',
      'AddContentApiProvider.java',
      'AnkiProviders.java',
      'AnkiDroidHelper.java',
      'AnkiChannelHandler.java',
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
          'Production Android Anki stack must compile on JVM:\n'
          '${compile.stdout}\n${compile.stderr}',
    );
  });

  for (final String scenario in <String>[
    'dual-db-same-id-kuma3-zero-official-hits',
    'dual-db-same-id-anki-debug-zero-official-hits',
    'empty-note-type-list-first-fields-spec2-and-spec1',
    'cross-process-target-sync-and-ipc-error',
    'permission-callback-cancellation-identity-and-preflight',
    'null-guards-and-storage-not-configured-code',
    'stale-note-id-blocked-after-target-switch',
    'aux-process-single-ipc-and-off-main-thread',
    'nfc-reading-filter-and-incomplete-model-retry',
  ]) {
    test(scenario, () async {
      final ProcessResult result = await Process.run(jdkTool('java'), <String>[
        '-cp',
        sandbox.path,
        'app.fushi.reader.AnkiHandlerContractHarness',
        scenario,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString().trim(), 'PASS $scenario');
    });
  }
}

const Map<String, String> _javaFixtures = <String, String>{
  'androidx/annotation/NonNull.java': r'''
package androidx.annotation;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
@Retention(RetentionPolicy.CLASS)
public @interface NonNull {}
''',
  'androidx/annotation/Nullable.java': r'''
package androidx.annotation;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
@Retention(RetentionPolicy.CLASS)
public @interface Nullable {}
''',
  'android/os/Build.java': r'''
package android.os;
public final class Build {
    public static final class VERSION {
        public static int SDK_INT = 35;
    }
    public static final class VERSION_CODES {
        public static final int M = 23;
    }
}
''',
  'android/os/Bundle.java': r'''
package android.os;
import java.util.HashMap;
import java.util.Map;
public class Bundle {
    public static final Bundle EMPTY = new Bundle();
    private final Map<String, Object> map = new HashMap<>();
    public void putString(String key, String value) { map.put(key, value); }
    public String getString(String key) {
        Object v = map.get(key);
        return v instanceof String ? (String) v : null;
    }
    public void putBoolean(String key, boolean value) { map.put(key, value); }
    public boolean getBoolean(String key, boolean defValue) {
        Object v = map.get(key);
        return v instanceof Boolean ? (Boolean) v : defValue;
    }
    public void putInt(String key, int value) { map.put(key, value); }
    public int getInt(String key, int defValue) {
        Object v = map.get(key);
        return v instanceof Integer ? (Integer) v : defValue;
    }
}
''',
  'android/os/Looper.java': r'''
package android.os;
public final class Looper {
    private static final Looper MAIN = new Looper();
    public static Looper getMainLooper() { return MAIN; }
    public static Looper myLooper() { return MAIN; }
}
''',
  'android/os/Handler.java': r'''
package android.os;
public class Handler {
    public Handler(Looper looper) {}
    public boolean post(Runnable r) { r.run(); return true; }
}
''',
  'android/util/Log.java': r'''
package android.util;
public final class Log {
    public static int w(String tag, String msg) { return 0; }
    public static int w(String tag, String msg, Throwable t) { return 0; }
}
''',
  'android/util/SparseArray.java': r'''
package android.util;
import java.util.ArrayList;
import java.util.List;
import java.util.TreeMap;
public class SparseArray<E> {
    private final TreeMap<Integer, E> map = new TreeMap<>();
    public void put(int key, E value) { map.put(key, value); }
    public E get(int key) { return map.get(key); }
    public int size() { return map.size(); }
    public int keyAt(int index) {
        List<Integer> keys = new ArrayList<>(map.keySet());
        return keys.get(index);
    }
}
''',
  'android/text/TextUtils.java': r'''
package android.text;
import java.util.ArrayList;
import java.util.List;
public final class TextUtils {
    public static String join(CharSequence delimiter, Iterable<?> tokens) {
        List<String> parts = new ArrayList<>();
        for (Object token : tokens) parts.add(String.valueOf(token));
        return String.join(delimiter, parts);
    }
    public static String join(CharSequence delimiter, Object[] tokens) {
        List<String> parts = new ArrayList<>();
        for (Object token : tokens) parts.add(String.valueOf(token));
        return String.join(delimiter, parts);
    }
}
''',
  'android/net/Uri.java': r'''
package android.net;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
public final class Uri {
    private final String scheme;
    private final String authority;
    private final List<String> path;
    private final Map<String, String> query;
    private final String raw;
    private Uri(String scheme, String authority, List<String> path, Map<String, String> query, String raw) {
        this.scheme = scheme;
        this.authority = authority;
        this.path = Collections.unmodifiableList(new ArrayList<>(path));
        this.query = Collections.unmodifiableMap(new LinkedHashMap<>(query));
        this.raw = raw;
    }
    public static Uri parse(String s) {
        int sep = s.indexOf("://");
        if (sep < 0) return new Uri("", "", Collections.emptyList(), Collections.emptyMap(), s);
        String scheme = s.substring(0, sep);
        String rest = s.substring(sep + 3);
        int q = rest.indexOf('?');
        String pathPart = q >= 0 ? rest.substring(0, q) : rest;
        String[] parts = pathPart.split("/");
        List<String> segs = new ArrayList<>();
        for (int i = 1; i < parts.length; i++) {
            if (!parts[i].isEmpty()) segs.add(parts[i]);
        }
        return new Uri(scheme, parts[0], segs, new LinkedHashMap<>(), s);
    }
    public static Uri fromParts(String scheme, String ssp, String fragment) {
        return new Uri(scheme, "", Collections.emptyList(), Collections.emptyMap(), scheme + ":" + ssp);
    }
    public static Uri withAppendedPath(Uri base, String segment) {
        List<String> segs = new ArrayList<>(base.path);
        segs.add(segment);
        return new Uri(base.scheme, base.authority, segs, base.query, null);
    }
    public static String encode(String s) {
        try { return URLEncoder.encode(s, StandardCharsets.UTF_8.name()); }
        catch (Exception e) { return s; }
    }
    public String getAuthority() { return authority; }
    public List<String> getPathSegments() { return path; }
    public String getPath() { return path.isEmpty() ? "" : "/" + String.join("/", path); }
    public String getLastPathSegment() { return path.isEmpty() ? null : path.get(path.size() - 1); }
    public Builder buildUpon() { return new Builder(this); }
    @Override public String toString() {
        if (raw != null) return raw;
        return scheme + "://" + authority + getPath();
    }
    public static final class Builder {
        private final String scheme;
        private String authority;
        private final List<String> path;
        private final Map<String, String> query;
        private Builder(Uri from) {
            scheme = from.scheme;
            authority = from.authority;
            path = new ArrayList<>(from.path);
            query = new LinkedHashMap<>(from.query);
        }
        public Builder authority(String value) { authority = value; return this; }
        public Builder appendPath(String segment) { path.add(segment); return this; }
        public Uri build() { return new Uri(scheme, authority, path, query, null); }
    }
}
''',
  'android/database/Cursor.java': r'''
package android.database;
import java.io.Closeable;
public interface Cursor extends Closeable {
    int getColumnIndex(String columnName);
    int getColumnIndexOrThrow(String columnName);
    boolean isNull(int columnIndex);
    long getLong(int columnIndex);
    int getInt(int columnIndex);
    String getString(int columnIndex);
    boolean moveToNext();
    boolean moveToFirst();
    @Override void close();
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
        Object v = values.get(key);
        return v == null ? null : v.toString();
    }
    public Long getAsLong(String key) {
        Object v = values.get(key);
        if (v == null) return null;
        if (v instanceof Number) return ((Number) v).longValue();
        return Long.parseLong(v.toString());
    }
}
''',
  'android/content/ContentResolver.java': r'''
package android.content;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
public abstract class ContentResolver {
    public abstract Cursor query(Uri uri, String[] projection, String selection,
                                 String[] selectionArgs, String sortOrder);
    public abstract Uri insert(Uri uri, ContentValues values);
    public abstract int update(Uri uri, ContentValues values, String where,
                               String[] selectionArgs);
    public abstract int delete(Uri uri, String where, String[] selectionArgs);
    public Bundle call(Uri uri, String method, String arg, Bundle extras) {
        return null;
    }
}
''',
  'android/content/ContentProvider.java': r'''
package android.content;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
public abstract class ContentProvider {
    private Context ctx;
    public Context getContext() { return ctx; }
    public abstract boolean onCreate();
    public Bundle call(String method, String arg, Bundle extras) { return null; }
    public abstract Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder);
    public abstract String getType(Uri uri);
    public abstract Uri insert(Uri uri, ContentValues values);
    public abstract int delete(Uri uri, String selection, String[] selectionArgs);
    public abstract int update(Uri uri, ContentValues values, String selection, String[] selectionArgs);
}
''',
  'android/content/SharedPreferences.java': r'''
package android.content;
import java.util.HashMap;
import java.util.Map;
public class SharedPreferences {
    private final Map<String, Object> values = new HashMap<>();
    public String getString(String key, String fallback) {
        Object v = values.get(key);
        return v instanceof String ? (String) v : fallback;
    }
    public long getLong(String key, long fallback) {
        Object v = values.get(key);
        return v instanceof Long ? (Long) v : fallback;
    }
    public Editor edit() { return new Editor(); }
    public class Editor {
        public Editor putString(String key, String value) { values.put(key, value); return this; }
        public Editor putLong(String key, long value) { values.put(key, value); return this; }
        public Editor remove(String key) { values.remove(key); return this; }
        public void apply() {}
    }
}
''',
  'android/content/Intent.java': r'''
package android.content;
import android.net.Uri;
public class Intent {
    public static final String ACTION_VIEW = "android.intent.action.VIEW";
    public static final int FLAG_GRANT_READ_URI_PERMISSION = 1;
    public static final int FLAG_ACTIVITY_NEW_TASK = 0x10000000;
    public final String action;
    public final Uri data;
    private String pkg;
    public int flags;
    public Intent(String action, Uri data) { this.action = action; this.data = data; }
    public Intent setPackage(String p) { this.pkg = p; return this; }
    public String getPackage() { return pkg; }
    public Intent addFlags(int f) { this.flags |= f; return this; }
}
''',
  'android/content/ActivityNotFoundException.java': r'''
package android.content;
public class ActivityNotFoundException extends RuntimeException {
    public ActivityNotFoundException(String msg) { super(msg); }
}
''',
  'android/provider/Settings.java': r'''
package android.provider;
public final class Settings {
    public static final String ACTION_APPLICATION_DETAILS_SETTINGS =
        "android.settings.APPLICATION_DETAILS_SETTINGS";
}
''',
  'android/content/pm/ApplicationInfo.java': r'''
package android.content.pm;
public class ApplicationInfo {
    public String packageName;
    public String label;
}
''',
  'android/content/pm/PackageInfo.java': r'''
package android.content.pm;
public class PackageInfo {
    public String[] requestedPermissions;
}
''',
  'android/content/pm/PermissionInfo.java': r'''
package android.content.pm;
public class PermissionInfo {
    public String name;
    public String packageName;
}
''',
  'android/content/pm/ProviderInfo.java': r'''
package android.content.pm;
import android.os.Bundle;
public class ProviderInfo {
    public String packageName;
    public Bundle metaData;
}
''',
  'android/content/pm/PackageManager.java': r'''
package android.content.pm;
public abstract class PackageManager {
    public static final int PERMISSION_GRANTED = 0;
    public static final int PERMISSION_DENIED = -1;
    public static final int GET_META_DATA = 128;
    public static final int GET_PERMISSIONS = 4096;
    public static class NameNotFoundException extends Exception {
        public NameNotFoundException(String msg) { super(msg); }
    }
    public abstract ProviderInfo resolveContentProvider(String authority, int flags);
    public abstract PermissionInfo getPermissionInfo(String permName, int flags) throws NameNotFoundException;
    public abstract PackageInfo getPackageInfo(String packageName, int flags) throws NameNotFoundException;
    public abstract ApplicationInfo getApplicationInfo(String packageName, int flags) throws NameNotFoundException;
    public CharSequence getApplicationLabel(ApplicationInfo info) {
        return info.label != null ? info.label : info.packageName;
    }
}
''',
  'android/content/Context.java': r'''
package android.content;
import android.content.pm.PackageManager;
import android.net.Uri;
public abstract class Context {
    public static final int MODE_PRIVATE = 0;
    public Context getApplicationContext() { return this; }
    public abstract String getPackageName();
    public abstract PackageManager getPackageManager();
    public abstract ContentResolver getContentResolver();
    public abstract SharedPreferences getSharedPreferences(String name, int mode);
    public abstract int checkPermissionState(String permission);
    public void grantUriPermission(String toPackage, Uri uri, int modeFlags) {}
    public void startActivity(Intent intent) {}
}
''',
  'android/app/Activity.java': r'''
package android.app;
import android.content.Context;
public abstract class Activity extends Context {
    public void requestPermissions(String[] permissions, int requestCode) {}
    public boolean shouldShowRequestPermissionRationale(String permission) { return false; }
}
''',
  'androidx/core/content/ContextCompat.java': r'''
package androidx.core.content;
import android.content.Context;
public final class ContextCompat {
    public static int checkSelfPermission(Context context, String permission) {
        return context.checkPermissionState(permission);
    }
}
''',
  'androidx/core/app/ActivityCompat.java': r'''
package androidx.core.app;
import android.app.Activity;
public final class ActivityCompat {
    public static void requestPermissions(Activity activity, String[] permissions, int requestCode) {
        activity.requestPermissions(permissions, requestCode);
    }
    public static boolean shouldShowRequestPermissionRationale(Activity activity, String permission) {
        return activity.shouldShowRequestPermissionRationale(permission);
    }
}
''',
  'androidx/core/content/FileProvider.java': r'''
package androidx.core.content;
import android.content.Context;
import android.net.Uri;
import java.io.File;
public final class FileProvider {
    public static Uri getUriForFile(Context context, String authority, File file) {
        return Uri.parse("content://" + authority + "/files/" + file.getName());
    }
}
''',
  'app/fushi/reader/BuildConfig.java': r'''
package app.fushi.reader;
public final class BuildConfig {
    public static final String APPLICATION_ID = "app.fushi.reader";
}
''',
  'app/fushi/reader/JavaCrashCapture.java': r'''
package app.fushi.reader;
import android.content.Context;
final class JavaCrashCapture {
    static String overrideProcessName;
    static String currentProcessName(Context context) {
        return overrideProcessName != null ? overrideProcessName : context.getPackageName();
    }
}
''',
  'io/flutter/embedding/engine/FlutterEngine.java': r'''
package io.flutter.embedding.engine;
public class FlutterEngine {}
''',
  'io/flutter/plugin/common/MethodCall.java': r'''
package io.flutter.plugin.common;
import java.util.Map;
public class MethodCall {
    public final String method;
    public final Object arguments;
    public MethodCall(String method, Object arguments) {
        this.method = method;
        this.arguments = arguments;
    }
    @SuppressWarnings("unchecked")
    public <T> T argument(String key) {
        if (!(arguments instanceof Map)) return null;
        return (T) ((Map<String, Object>) arguments).get(key);
    }
}
''',
  'io/flutter/plugin/common/MethodChannel.java': r'''
package io.flutter.plugin.common;
public class MethodChannel {
    public interface MethodCallHandler {
        void onMethodCall(MethodCall call, Result result);
    }
    public interface Result {
        void success(Object result);
        void error(String errorCode, String errorMessage, Object errorDetails);
        void notImplemented();
    }
}
''',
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
        public static final String ORD = "ord";
        public static final String NAME = "card_template_name";
        public static final String QUESTION_FORMAT = "question_format";
        public static final String ANSWER_FORMAT = "answer_format";
    }
    public static final class AnkiMedia {
        public static final Uri CONTENT_URI = Uri.withAppendedPath(AUTHORITY_URI, "media");
        public static final String FILE_URI = "file_uri";
        public static final String PREFERRED_NAME = "preferred_name";
    }
}
''',
  'com/ichi2/anki/api/NoteInfo.java': r'''
package com.ichi2.anki.api;
import java.util.Set;
public class NoteInfo {
    private final long id;
    private final String[] fields;
    private final Set<String> tags;
    public NoteInfo(long id, String[] fields, Set<String> tags) {
        this.id = id;
        this.fields = fields;
        this.tags = tags;
    }
    public long getId() { return id; }
    public String[] getFields() { return fields; }
    public Set<String> getTags() { return tags; }
}
''',
  'com/ichi2/anki/api/AddContentApi.java': r'''
package com.ichi2.anki.api;
import android.content.Context;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.Set;
public class AddContentApi {
    public static final String READ_WRITE_PERMISSION = "com.ichi2.anki.permission.READ_WRITE_DATABASE";
    public static int officialApiCalls = 0;
    public AddContentApi(Context context) {}
    public Map<Long, String> getDeckList() { officialApiCalls++; return Collections.emptyMap(); }
    public Map<Long, String> getModelList() { officialApiCalls++; return Collections.emptyMap(); }
    public Map<Long, String> getModelList(int min) { officialApiCalls++; return Collections.emptyMap(); }
    public String getModelName(long id) { officialApiCalls++; return null; }
    public String[] getFieldList(long id) { officialApiCalls++; return null; }
    public String getDeckName(long id) { officialApiCalls++; return null; }
    public Long addNewDeck(String name) { officialApiCalls++; return null; }
    public Long addNote(long mid, long did, String[] fields, Set<String> tags) { officialApiCalls++; return null; }
    public NoteInfo getNote(long nid) { officialApiCalls++; return null; }
    public boolean updateNoteFields(long nid, String[] fields) { officialApiCalls++; return false; }
    public boolean updateNoteTags(long nid, Set<String> tags) { officialApiCalls++; return false; }
    public List<NoteInfo> findDuplicateNotes(long mid, String key) { officialApiCalls++; return Collections.emptyList(); }
    public Long addNewCustomModel(String name, String[] fields, String[] cards, String[] qfmt, String[] afmt, String css, Long did, Integer sortIdx) {
        officialApiCalls++; return null;
    }
}
''',
  'app/fushi/reader/AnkiHandlerContractHarness.java': r'''
package app.fushi.reader;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.PermissionInfo;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import com.ichi2.anki.api.AddContentApi;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public final class AnkiHandlerContractHarness {
    static final String MAIN_PKG = "com.ichi2.anki";
    static final String KUMA3_PKG = "io.github.pedrubik2000.kuma3";
    static final String DEBUG_PKG = "com.ichi2.anki.debug";
    static final long SHARED_NOTE_ID = 100L;
    static final long SHARED_MODEL_ID = 200L;
    static final long EMPTY_MODEL_ID = 201L;
    static final long SHARED_DECK_ID = 300L;

    static void check(boolean condition, String msg) {
        if (!condition) throw new AssertionError(msg);
    }

    static final class RowsCursor implements Cursor {
        private final List<String> cols;
        private final List<Object[]> rows;
        private int pos = -1;
        RowsCursor(String[] cols, List<Object[]> rows) {
            this.cols = Arrays.asList(cols);
            this.rows = rows;
        }
        public int getColumnIndex(String name) { return cols.indexOf(name); }
        public int getColumnIndexOrThrow(String name) {
            int i = cols.indexOf(name);
            if (i < 0) throw new IllegalArgumentException("no col " + name);
            return i;
        }
        public boolean isNull(int i) { return rows.get(pos)[i] == null; }
        public long getLong(int i) { return ((Number) rows.get(pos)[i]).longValue(); }
        public int getInt(int i) { return ((Number) rows.get(pos)[i]).intValue(); }
        public String getString(int i) {
            Object v = rows.get(pos)[i];
            return v == null ? null : v.toString();
        }
        public boolean moveToNext() { return ++pos < rows.size(); }
        public boolean moveToFirst() { pos = 0; return !rows.isEmpty(); }
        public void close() {}
    }

    static final class FakeCollection {
        final String packageName;
        final String authority;
        int hits = 0;
        final Map<Long, String> decks = new LinkedHashMap<>();
        final Map<Long, String> modelNames = new LinkedHashMap<>();
        final Map<Long, String> modelFields = new LinkedHashMap<>();
        final Map<Long, String> modelCss = new LinkedHashMap<>();
        final Map<Long, Map<Integer, String[]>> modelTemplates = new LinkedHashMap<>();
        final Map<Long, Long> noteMid = new LinkedHashMap<>();
        final Map<Long, String> noteFlds = new LinkedHashMap<>();
        final Map<Long, String> noteTags = new LinkedHashMap<>();
        final Map<Long, Map<Integer, Long>> cardDecks = new LinkedHashMap<>();
        final List<String> mediaInserted = new ArrayList<>();
        final List<String> queriesSeen = new ArrayList<>();
        boolean failDeckInsert = false;
        boolean returnNullNotesV2 = false;
        boolean failTemplateUpdateOnce = false;
        long nextNoteId = 900L;
        long nextModelId = 500L;

        FakeCollection(String packageName, String prefix) {
            this.packageName = packageName;
            this.authority = AnkiDroidTarget.authorityFor(packageName);
            decks.put(SHARED_DECK_ID, prefix + "Deck");
            modelNames.put(SHARED_MODEL_ID, "Lapis");
            modelFields.put(SHARED_MODEL_ID, "Word\u001fMeaning");
            modelCss.put(SHARED_MODEL_ID, "." + prefix + " { color: blue; }");
            Map<Integer, String[]> tmpls = new LinkedHashMap<>();
            tmpls.put(0, new String[] {"Card 1", prefix + "Front", prefix + "Back"});
            modelTemplates.put(SHARED_MODEL_ID, tmpls);

            modelNames.put(EMPTY_MODEL_ID, "EmptyModel");
            modelFields.put(EMPTY_MODEL_ID, "Word\u001fMeaning");
            modelCss.put(EMPTY_MODEL_ID, "");
            modelTemplates.put(EMPTY_MODEL_ID, new LinkedHashMap<>());

            noteMid.put(SHARED_NOTE_ID, SHARED_MODEL_ID);
            noteFlds.put(SHARED_NOTE_ID, prefix + "猫\u001f" + prefix + "cat fushi://source?sourceId=11111111-1111-4111-8111-111111111111");
            noteTags.put(SHARED_NOTE_ID, "fushi");
            Map<Integer, Long> cards = new LinkedHashMap<>();
            cards.put(0, SHARED_DECK_ID);
            cardDecks.put(SHARED_NOTE_ID, cards);
        }

        Cursor query(Uri uri, String[] proj, String sel, String[] args) {
            hits++;
            List<String> s = uri.getPathSegments();
            queriesSeen.add(String.join("/", s) + "|" + sel);
            List<Object[]> rows = new ArrayList<>();
            if (s.equals(Collections.singletonList("decks"))) {
                for (Map.Entry<Long, String> e : decks.entrySet()) {
                    rows.add(new Object[] {e.getKey(), e.getValue()});
                }
                return new RowsCursor(new String[] {"deck_id", "deck_name"}, rows);
            }
            if (s.equals(Collections.singletonList("models"))) {
                for (Map.Entry<Long, String> e : modelNames.entrySet()) {
                    rows.add(new Object[] {e.getKey(), e.getValue(), modelFields.get(e.getKey())});
                }
                return new RowsCursor(new String[] {"_id", "name", "field_names"}, rows);
            }
            if (s.size() == 2 && s.get(0).equals("models")) {
                long mid = Long.parseLong(s.get(1));
                if (!modelNames.containsKey(mid)) return new RowsCursor(new String[] {"name", "field_names", "css"}, rows);
                rows.add(new Object[] {modelNames.get(mid), modelFields.get(mid), modelCss.get(mid)});
                return new RowsCursor(new String[] {"name", "field_names", "css"}, rows);
            }
            if (s.size() == 3 && s.get(0).equals("models") && s.get(2).equals("templates")) {
                long mid = Long.parseLong(s.get(1));
                Map<Integer, String[]> tmpls = modelTemplates.getOrDefault(mid, Collections.emptyMap());
                for (Map.Entry<Integer, String[]> e : tmpls.entrySet()) {
                    rows.add(new Object[] {e.getKey(), e.getValue()[0], e.getValue()[1], e.getValue()[2]});
                }
                return new RowsCursor(new String[] {"ord", "card_template_name", "question_format", "answer_format"}, rows);
            }
            if (s.equals(Collections.singletonList("notes"))) {
                // Mirror CardContentProvider: return null cursor when 0 matches!
                for (Map.Entry<Long, String> e : noteFlds.entrySet()) {
                    long nid = e.getKey();
                    long mid = noteMid.get(nid);
                    String flds = e.getValue();
                    boolean match = false;
                    if (sel != null && sel.startsWith("mid:")) {
                        match = mid == Long.parseLong(sel.substring(4));
                    } else if (sel != null && sel.contains("sourceId=")) {
                        String needle = sel.replace("*:*", "").replace("*", "");
                        match = flds.contains(needle);
                    }
                    if (match) {
                        rows.add(new Object[] {nid, mid, flds, noteTags.get(nid)});
                    }
                }
                if (rows.isEmpty()) return null;
                return new RowsCursor(new String[] {"_id", "mid", "flds", "tags"}, rows);
            }
            if (s.equals(Collections.singletonList("notes_v2"))) {
                if (returnNullNotesV2) return null;
                for (Map.Entry<Long, String> e : noteFlds.entrySet()) {
                    long nid = e.getKey();
                    long mid = noteMid.get(nid);
                    String flds = e.getValue();
                    String first = flds.contains("\u001f") ? flds.substring(0, flds.indexOf('\u001f')) : flds;
                    long csum = DirectAnkiProvider.fieldChecksum(first);
                    boolean match = false;
                    if ("mid=?".equals(sel) && args != null && args.length == 1) {
                        match = mid == Long.parseLong(args[0]);
                    } else if (sel != null && sel.contains("mid=" + mid + " ") && sel.contains("csum in (" + csum + ")")) {
                        match = true;
                    }
                    if (match) {
                        rows.add(new Object[] {nid, mid, flds, noteTags.get(nid)});
                    }
                }
                return new RowsCursor(new String[] {"_id", "mid", "flds", "tags"}, rows);
            }
            if (s.size() == 2 && s.get(0).equals("notes")) {
                long nid = Long.parseLong(s.get(1));
                if (noteFlds.containsKey(nid)) {
                    rows.add(new Object[] {nid, noteMid.get(nid), noteFlds.get(nid), noteTags.get(nid)});
                }
                return new RowsCursor(new String[] {"_id", "mid", "flds", "tags"}, rows);
            }
            if (s.size() == 3 && s.get(0).equals("notes") && s.get(2).equals("cards")) {
                long nid = Long.parseLong(s.get(1));
                Map<Integer, Long> cards = cardDecks.getOrDefault(nid, Collections.emptyMap());
                for (Map.Entry<Integer, Long> e : cards.entrySet()) {
                    rows.add(new Object[] {e.getKey(), e.getValue()});
                }
                return new RowsCursor(new String[] {"ord", "deck_id"}, rows);
            }
            throw new UnsupportedOperationException("query " + uri);
        }

        Uri insert(Uri uri, ContentValues values) {
            hits++;
            List<String> s = uri.getPathSegments();
            if (s.equals(Collections.singletonList("decks"))) {
                if (failDeckInsert) return null;
                long id = 400L + decks.size();
                decks.put(id, values.getAsString("deck_name"));
                return Uri.parse("content://" + authority + "/decks/" + id);
            }
            if (s.equals(Collections.singletonList("notes"))) {
                long id = nextNoteId++;
                noteMid.put(id, values.getAsLong("mid"));
                noteFlds.put(id, values.getAsString("flds"));
                noteTags.put(id, values.getAsString("tags"));
                Map<Integer, Long> cards = new LinkedHashMap<>();
                cards.put(0, 1L);
                cardDecks.put(id, cards);
                return Uri.parse("content://" + authority + "/notes/" + id);
            }
            if (s.equals(Collections.singletonList("models"))) {
                long id = nextModelId++;
                modelNames.put(id, values.getAsString("name"));
                modelFields.put(id, values.getAsString("field_names"));
                modelCss.put(id, values.getAsString("css"));
                Map<Integer, String[]> tmpls = new LinkedHashMap<>();
                tmpls.put(0, new String[] {"Card 1", "{{placeholder}}", "{{placeholder}}"});
                modelTemplates.put(id, tmpls);
                return Uri.parse("content://" + authority + "/models/" + id);
            }
            if (s.equals(Collections.singletonList("media"))) {
                String name = values.getAsString("preferred_name") + ".mp3";
                mediaInserted.add(name);
                return Uri.parse("content://" + authority + "/media/" + name);
            }
            throw new UnsupportedOperationException("insert " + uri);
        }

        int update(Uri uri, ContentValues values) {
            hits++;
            List<String> s = uri.getPathSegments();
            if (s.size() == 2 && s.get(0).equals("notes")) {
                long nid = Long.parseLong(s.get(1));
                if (!noteFlds.containsKey(nid)) return 0;
                if (values.containsKey("flds")) noteFlds.put(nid, values.getAsString("flds"));
                if (values.containsKey("tags")) noteTags.put(nid, values.getAsString("tags"));
                return 1;
            }
            if (s.size() == 4 && s.get(0).equals("notes") && s.get(2).equals("cards")) {
                long nid = Long.parseLong(s.get(1));
                int ord = Integer.parseInt(s.get(3));
                cardDecks.get(nid).put(ord, values.getAsLong("deck_id"));
                return 1;
            }
            if (s.size() == 2 && s.get(0).equals("models")) {
                long mid = Long.parseLong(s.get(1));
                if (!modelCss.containsKey(mid)) return 0;
                if (values.containsKey("css")) modelCss.put(mid, values.getAsString("css"));
                return 1;
            }
            if (s.size() == 4 && s.get(0).equals("models") && s.get(2).equals("templates")) {
                if (failTemplateUpdateOnce) {
                    failTemplateUpdateOnce = false;
                    return 0;
                }
                long mid = Long.parseLong(s.get(1));
                int ord = Integer.parseInt(s.get(3));
                String[] existing = modelTemplates.get(mid).get(ord);
                if (existing == null) return 0;
                if (values.containsKey("card_template_name")) {
                    existing[0] = values.getAsString("card_template_name");
                }
                existing[1] = values.getAsString("question_format");
                existing[2] = values.getAsString("answer_format");
                return 1;
            }
            throw new UnsupportedOperationException("update " + uri);
        }

        int delete(Uri uri) {
            hits++;
            List<String> s = uri.getPathSegments();
            if (s.size() == 2 && s.get(0).equals("notes")) {
                long nid = Long.parseLong(s.get(1));
                if (!noteFlds.containsKey(nid)) return 0;
                noteFlds.remove(nid);
                noteMid.remove(nid);
                noteTags.remove(nid);
                cardDecks.remove(nid);
                return 1;
            }
            return 0;
        }
    }

    static final class FakeActivity extends Activity {
        final Map<String, FakeCollection> collections = new LinkedHashMap<>();
        final Map<String, Integer> providerSpec = new HashMap<>();
        final Map<String, String> providerOwnerOverride = new HashMap<>();
        final Map<String, String> permissionOwnerOverride = new HashMap<>();
        final Set<String> missingPermissions = new HashSet<>();
        final Set<String> grantedPermissions = new HashSet<>();
        final Set<String> rationalePermissions = new HashSet<>();
        String[] selfDeclaredPermissions = new String[] {
            AnkiDroidTarget.permissionFor(MAIN_PKG),
            AnkiDroidTarget.permissionFor(KUMA3_PKG),
            AnkiDroidTarget.permissionFor(DEBUG_PKG),
        };
        final Map<String, SharedPreferences> prefs = new HashMap<>();
        final List<String> grantedUriPackages = new ArrayList<>();
        final List<Intent> startedIntents = new ArrayList<>();
        String[] lastRequestedPermissions;
        int lastRequestCode = -1;
        RuntimeException requestPermissionThrow;
        FakeActivity mainProcessPeer;
        boolean failTargetStateIpc = false;
        boolean returnNullTargetStateIpc = false;
        final List<String> targetStateIpcThreads = Collections.synchronizedList(new ArrayList<>());
        final List<String> targetStateIpcMethods = Collections.synchronizedList(new ArrayList<>());

        void register(FakeCollection col, int spec) {
            collections.put(col.authority, col);
            providerSpec.put(col.authority, spec);
        }

        @Override public String getPackageName() { return "app.fushi.reader"; }
        @Override public int checkPermissionState(String permission) {
            return grantedPermissions.contains(permission)
                ? PackageManager.PERMISSION_GRANTED
                : PackageManager.PERMISSION_DENIED;
        }
        @Override public void requestPermissions(String[] permissions, int requestCode) {
            if (requestPermissionThrow != null) throw requestPermissionThrow;
            lastRequestedPermissions = permissions;
            lastRequestCode = requestCode;
        }
        @Override public boolean shouldShowRequestPermissionRationale(String permission) {
            return rationalePermissions.contains(permission);
        }
        @Override public void grantUriPermission(String toPackage, Uri uri, int modeFlags) {
            grantedUriPackages.add(toPackage);
        }
        @Override public void startActivity(Intent intent) { startedIntents.add(intent); }
        @Override public SharedPreferences getSharedPreferences(String name, int mode) {
            return prefs.computeIfAbsent(name, k -> new SharedPreferences());
        }
        @Override public PackageManager getPackageManager() {
            return new PackageManager() {
                @Override public ProviderInfo resolveContentProvider(String authority, int flags) {
                    FakeCollection col = collections.get(authority);
                    if (col == null) return null;
                    ProviderInfo info = new ProviderInfo();
                    info.packageName = providerOwnerOverride.getOrDefault(authority, col.packageName);
                    if ((flags & GET_META_DATA) != 0) {
                        Bundle meta = new Bundle();
                        meta.putInt("com.ichi2.anki.provider.spec", providerSpec.getOrDefault(authority, 2));
                        info.metaData = meta;
                    }
                    return info;
                }
                @Override public PermissionInfo getPermissionInfo(String permName, int flags) throws NameNotFoundException {
                    if (missingPermissions.contains(permName)) throw new NameNotFoundException(permName);
                    PermissionInfo info = new PermissionInfo();
                    info.name = permName;
                    String owner = permissionOwnerOverride.get(permName);
                    if (owner == null) {
                        for (FakeCollection col : collections.values()) {
                            if (AnkiDroidTarget.permissionFor(col.packageName).equals(permName)) {
                                owner = col.packageName;
                                break;
                            }
                        }
                    }
                    if (owner == null) throw new NameNotFoundException(permName);
                    info.packageName = owner;
                    return info;
                }
                @Override public PackageInfo getPackageInfo(String pkg, int flags) throws NameNotFoundException {
                    PackageInfo info = new PackageInfo();
                    info.requestedPermissions = selfDeclaredPermissions;
                    return info;
                }
                @Override public ApplicationInfo getApplicationInfo(String pkg, int flags) {
                    ApplicationInfo info = new ApplicationInfo();
                    info.packageName = pkg;
                    info.label = pkg;
                    return info;
                }
            };
        }
        @Override public ContentResolver getContentResolver() {
            return new ContentResolver() {
                private FakeCollection targetFor(Uri uri) {
                    FakeCollection col = collections.get(uri.getAuthority());
                    if (col == null) throw new IllegalStateException("No provider for " + uri);
                    return col;
                }
                @Override public Cursor query(Uri uri, String[] p, String s, String[] a, String o) {
                    return targetFor(uri).query(uri, p, s, a);
                }
                @Override public Uri insert(Uri uri, ContentValues v) {
                    return targetFor(uri).insert(uri, v);
                }
                @Override public int update(Uri uri, ContentValues v, String w, String[] a) {
                    return targetFor(uri).update(uri, v);
                }
                @Override public int delete(Uri uri, String w, String[] a) {
                    return targetFor(uri).delete(uri);
                }
                @Override public Bundle call(Uri uri, String method, String arg, Bundle extras) {
                    if (!AnkiTargetStateProvider.uri(FakeActivity.this).toString().equals(uri.toString())) {
                        throw new IllegalStateException("Unexpected provider call: " + uri);
                    }
                    targetStateIpcThreads.add(Thread.currentThread().getName());
                    targetStateIpcMethods.add(method);
                    if (failTargetStateIpc) throw new SecurityException("IPC failed");
                    if (returnNullTargetStateIpc) return null;
                    return AnkiTargetStateProvider.handleCall(
                        mainProcessPeer != null ? mainProcessPeer : FakeActivity.this,
                        method, arg);
                }
            };
        }
    }

    static final class CallOutcome {
        Object value;
        String errorCode;
        String errorMessage;
        boolean notImplemented;
        final CountDownLatch latch = new CountDownLatch(1);
    }

    static CallOutcome invoke(AnkiChannelHandler handler, String method, Map<String, Object> args) throws Exception {
        CallOutcome out = new CallOutcome();
        handler.handler().onMethodCall(new MethodCall(method, args), new MethodChannel.Result() {
            @Override public void success(Object r) { out.value = r; out.latch.countDown(); }
            @Override public void error(String c, String m, Object d) {
                out.errorCode = c; out.errorMessage = m; out.latch.countDown();
            }
            @Override public void notImplemented() { out.notImplemented = true; out.latch.countDown(); }
        });
        check(out.latch.await(5, TimeUnit.SECONDS), "Method " + method + " timed out");
        return out;
    }

    @SuppressWarnings("unchecked")
    static void runDualDbIsolation(String secondaryPkg, String prefix) throws Exception {
        AddContentApi.officialApiCalls = 0;
        JavaCrashCapture.overrideProcessName = "app.fushi.reader";
        FakeActivity act = new FakeActivity();
        FakeCollection official = new FakeCollection(MAIN_PKG, "official_");
        FakeCollection secondary = new FakeCollection(secondaryPkg, prefix);
        act.register(official, 2);
        act.register(secondary, 2);
        act.grantedPermissions.add(AnkiDroidTarget.permissionFor(MAIN_PKG));
        act.grantedPermissions.add(AnkiDroidTarget.permissionFor(secondaryPkg));

        AnkiChannelHandler handler = new AnkiChannelHandler(act);
        Map<String, Object> pickArgs = new HashMap<>();
        pickArgs.put("package", secondaryPkg);
        CallOutcome picked = invoke(handler, "setAnkiApp", pickArgs);
        check(picked.errorCode == null, "setAnkiApp failed: " + picked.errorMessage);

        // 1. notesInfo (formerly hit bare Note.CONTENT_URI in modelIdForNote!)
        Map<String, Object> infoArgs = new HashMap<>();
        infoArgs.put("noteId", SHARED_NOTE_ID);
        CallOutcome info = invoke(handler, "notesInfo", infoArgs);
        check(info.errorCode == null && info.value instanceof Map, "notesInfo failed: " + info.errorMessage);
        Map<String, String> fields = (Map<String, String>) info.value;
        check((prefix + "猫").equals(fields.get("Word")), "notesInfo returned wrong collection word: " + fields);

        // 2. updateNoteFields (keep sourceId link in Meaning so step 5 finds it too)
        Map<String, Object> updArgs = new HashMap<>();
        updArgs.put("noteId", SHARED_NOTE_ID);
        Map<String, String> newFields = new HashMap<>();
        newFields.put("Meaning", prefix + "updated fushi://source?sourceId=11111111-1111-4111-8111-111111111111");
        updArgs.put("fieldValues", newFields);
        CallOutcome upd = invoke(handler, "updateNoteFields", updArgs);
        check(upd.errorCode == null, "updateNoteFields failed: " + upd.errorMessage);
        check(secondary.noteFlds.get(SHARED_NOTE_ID).contains(prefix + "updated"), "secondary note not updated");
        check(!official.noteFlds.get(SHARED_NOTE_ID).contains(prefix + "updated"), "official note corrupted!");

        // 3. readNoteType / updateNoteTypeStyling / updateNoteTypeTemplates (formerly bare Model.CONTENT_URI!)
        Map<String, Object> readModelArgs = new HashMap<>();
        readModelArgs.put("noteTypeName", "Lapis");
        CallOutcome readModel = invoke(handler, "readNoteType", readModelArgs);
        check(readModel.errorCode == null && readModel.value instanceof Map, "readNoteType failed: " + readModel.errorMessage);
        Map<String, Object> modelMap = (Map<String, Object>) readModel.value;
        check(("." + prefix + " { color: blue; }").equals(modelMap.get("css")), "readNoteType read wrong collection CSS");

        Map<String, Object> cssArgs = new HashMap<>();
        cssArgs.put("noteTypeName", "Lapis");
        cssArgs.put("css", "." + prefix + " { color: green; }");
        CallOutcome cssRes = invoke(handler, "updateNoteTypeStyling", cssArgs);
        check(Boolean.TRUE.equals(cssRes.value), "updateNoteTypeStyling failed");
        check(("." + prefix + " { color: green; }").equals(secondary.modelCss.get(SHARED_MODEL_ID)), "secondary CSS not updated");

        Map<String, Object> tmplArgs = new HashMap<>();
        tmplArgs.put("noteTypeName", "Lapis");
        ArrayList<Map<String, String>> tmplList = new ArrayList<>();
        Map<String, String> t0 = new HashMap<>();
        t0.put("name", "Card 1");
        t0.put("front", prefix + "NewFront");
        t0.put("back", prefix + "NewBack");
        tmplList.add(t0);
        tmplArgs.put("templates", tmplList);
        CallOutcome tmplRes = invoke(handler, "updateNoteTypeTemplates", tmplArgs);
        check(Boolean.TRUE.equals(tmplRes.value), "updateNoteTypeTemplates failed");
        check((prefix + "NewFront").equals(secondary.modelTemplates.get(SHARED_MODEL_ID).get(0)[1]), "secondary template not updated");

        // 4. listFirstFields
        Map<String, Object> listArgs = new HashMap<>();
        listArgs.put("model", "Lapis");
        CallOutcome listRes = invoke(handler, "listFirstFields", listArgs);
        check(listRes.errorCode == null && ((List<?>) listRes.value).contains(prefix + "猫"), "listFirstFields failed");

        // 5. findNotesBySourceId
        Map<String, Object> srcArgs = new HashMap<>();
        srcArgs.put("sourceId", "11111111-1111-4111-8111-111111111111");
        CallOutcome srcRes = invoke(handler, "findNotesBySourceId", srcArgs);
        check(srcRes.errorCode == null && ((List<?>) srcRes.value).contains(SHARED_NOTE_ID), "findNotesBySourceId failed");

        // 6. addFileToMedia
        Map<String, Object> mediaArgs = new HashMap<>();
        mediaArgs.put("filename", "/tmp/clip.mp3");
        mediaArgs.put("preferredName", "clip");
        CallOutcome mediaRes = invoke(handler, "addFileToMedia", mediaArgs);
        check(mediaRes.errorCode == null, "addFileToMedia failed: " + mediaRes.errorMessage);
        check(act.grantedUriPackages.equals(Collections.singletonList(secondaryPkg)), "URI permission granted to wrong pkg");

        // 7. addNote & checkForDuplicates
        Map<String, Object> addArgs = new HashMap<>();
        addArgs.put("model", "Lapis");
        addArgs.put("deck", prefix + "Deck");
        addArgs.put("fields", new ArrayList<>(Arrays.asList(prefix + "犬", "dog")));
        addArgs.put("tags", new ArrayList<>(Collections.singletonList("fushi")));
        CallOutcome addRes = invoke(handler, "addNote", addArgs);
        check(addRes.errorCode == null && addRes.value instanceof Long, "addNote failed: " + addRes.errorMessage);

        Map<String, Object> dupArgs = new HashMap<>();
        dupArgs.put("models", new ArrayList<>(Collections.singletonList("Lapis")));
        dupArgs.put("key", prefix + "犬");
        CallOutcome dupRes = invoke(handler, "checkForDuplicates", dupArgs);
        check(Boolean.TRUE.equals(dupRes.value), "checkForDuplicates should find added note");

        // 8. openNote
        Map<String, Object> openArgs = new HashMap<>();
        openArgs.put("noteId", SHARED_NOTE_ID);
        CallOutcome openRes = invoke(handler, "openNote", openArgs);
        check(Boolean.TRUE.equals(openRes.value), "openNote failed");
        check(secondaryPkg.equals(act.startedIntents.get(0).getPackage()), "openNote targeted wrong package");

        // CRITICAL ASSERTION: ZERO touches to official AnkiDroid!
        check(official.hits == 0, "Expected 0 hits to official provider, got " + official.hits);
        check(AddContentApi.officialApiCalls == 0, "Expected 0 calls to official AddContentApi, got " + AddContentApi.officialApiCalls);
    }

    public static void main(String[] args) throws Exception {
        String scenario = args[0];
        switch (scenario) {
            case "dual-db-same-id-kuma3-zero-official-hits":
                runDualDbIsolation(KUMA3_PKG, "kuma3_");
                break;
            case "dual-db-same-id-anki-debug-zero-official-hits":
                runDualDbIsolation(DEBUG_PKG, "debug_");
                break;
            case "empty-note-type-list-first-fields-spec2-and-spec1": {
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                FakeActivity act = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                act.register(kuma, 2);
                act.grantedPermissions.add(AnkiDroidTarget.permissionFor(KUMA3_PKG));
                AnkiChannelHandler handler = new AnkiChannelHandler(act);

                Map<String, Object> argsMap = new HashMap<>();
                argsMap.put("model", "EmptyModel");
                CallOutcome emptyRes = invoke(handler, "listFirstFields", argsMap);
                check(emptyRes.errorCode == null && emptyRes.value instanceof List && ((List<?>) emptyRes.value).isEmpty(),
                    "spec-2 empty note type must return [] instead of throwing: " + emptyRes.errorMessage);
                check(kuma.queriesSeen.stream().anyMatch(q -> q.startsWith("notes_v2|mid=?")),
                    "spec-2 provider must use notes_v2 parameterized query: " + kuma.queriesSeen);

                // Spec-1 legacy provider falls back to /notes
                kuma.queriesSeen.clear();
                act.providerSpec.put(kuma.authority, 1);
                argsMap.put("model", "Lapis");
                CallOutcome spec1Res = invoke(handler, "listFirstFields", argsMap);
                check(spec1Res.errorCode == null && ((List<?>) spec1Res.value).contains("k_猫"),
                    "spec-1 provider must still work via /notes");
                check(kuma.queriesSeen.stream().anyMatch(q -> q.startsWith("notes|mid:")),
                    "spec-1 provider must fall back to /notes: " + kuma.queriesSeen);
                break;
            }
            case "cross-process-target-sync-and-ipc-error": {
                FakeActivity mainProc = new FakeActivity();
                FakeCollection official = new FakeCollection(MAIN_PKG, "o_");
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                mainProc.register(official, 2);
                mainProc.register(kuma, 2);

                FakeActivity popupProc = new FakeActivity();
                popupProc.register(official, 2);
                popupProc.register(kuma, 2);
                popupProc.mainProcessPeer = mainProc;

                // Main process switches to kuma3; popup's own prefs remain empty.
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                check(AnkiTargetAccess.setPreferredPackage(mainProc, KUMA3_PKG), "main setPreferredPackage");

                JavaCrashCapture.overrideProcessName = "app.fushi.reader:popup";
                AnkiDroidTarget popupResolved = AnkiTargetAccess.resolve(popupProc);
                check(popupResolved != null && KUMA3_PKG.equals(popupResolved.packageName),
                    "popup process must immediately see kuma3 after main process switch");
                check(KUMA3_PKG.equals(AnkiTargetAccess.preferredPackage(popupProc)),
                    "popup preferredPackage must match main process");

                // Popup clears back to Automatic -> main sees official immediately.
                check(AnkiTargetAccess.setPreferredPackage(popupProc, null), "popup clear preferred");
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                AnkiDroidTarget mainResolved = AnkiTargetAccess.resolve(mainProc);
                check(mainResolved != null && MAIN_PKG.equals(mainResolved.packageName),
                    "main must observe Automatic after popup cleared preference");

                // IPC failure must throw, never silently pretend Automatic.
                JavaCrashCapture.overrideProcessName = "app.fushi.reader:popup";
                popupProc.failTargetStateIpc = true;
                boolean threwOnError = false;
                try { AnkiTargetAccess.resolve(popupProc); } catch (IllegalStateException e) { threwOnError = true; }
                check(threwOnError, "IPC exception must throw IllegalStateException");

                popupProc.failTargetStateIpc = false;
                popupProc.returnNullTargetStateIpc = true;
                boolean threwOnNull = false;
                try { AnkiTargetAccess.preferredPackage(popupProc); } catch (IllegalStateException e) { threwOnNull = true; }
                check(threwOnNull, "null IPC bundle must throw IllegalStateException");
                break;
            }
            case "permission-callback-cancellation-identity-and-preflight": {
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                FakeActivity act = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                act.register(kuma, 2);
                String perm = AnkiDroidTarget.permissionFor(KUMA3_PKG);
                AnkiChannelHandler handler = new AnkiChannelHandler(act);

                // 1) No pending request -> returns false
                check(!handler.onRequestPermissionsResult(AnkiChannelHandler.AD_PERM_REQUEST, new String[] {perm}, new int[] {0}),
                    "must not consume when nothing pending");

                // 2) Preflight: missing PermissionInfo -> unavailable (no dialog launched)
                act.missingPermissions.add(perm);
                CallOutcome unavail = invoke(handler, "requestAnkidroidPermissions", null);
                check("unavailable".equals(unavail.value), "missing PermissionInfo must return unavailable, got " + unavail.value);
                check(act.lastRequestedPermissions == null, "must not launch requestPermissions when unavailable");
                act.missingPermissions.clear();

                // 3) Preflight: PermissionInfo owned by wrong package -> unavailable
                act.permissionOwnerOverride.put(perm, MAIN_PKG);
                CallOutcome wrongOwner = invoke(handler, "requestAnkidroidPermissions", null);
                check("unavailable".equals(wrongOwner.value), "mismatched permission owner must return unavailable");
                act.permissionOwnerOverride.clear();

                // 4) Preflight: ProviderInfo owned by wrong package -> unavailable
                act.providerOwnerOverride.put(kuma.authority, MAIN_PKG);
                CallOutcome wrongProv = invoke(handler, "requestAnkidroidPermissions", null);
                check("unavailable".equals(wrongProv.value), "mismatched provider owner must return unavailable");
                act.providerOwnerOverride.clear();

                // 5) Preflight: Self manifest missing permission -> unavailable
                String[] savedSelf = act.selfDeclaredPermissions;
                act.selfDeclaredPermissions = new String[] {AnkiDroidTarget.permissionFor(MAIN_PKG)};
                CallOutcome notDeclared = invoke(handler, "requestAnkidroidPermissions", null);
                check("unavailable".equals(notDeclared.value), "undeclared manifest permission must return unavailable");
                act.selfDeclaredPermissions = savedSelf;

                // 6) Cancelled callback (empty arrays) with rationale=false -> DENIED, NEVER permanently_denied!
                CallOutcome pendingCancel = new CallOutcome();
                handler.handler().onMethodCall(new MethodCall("requestAnkidroidPermissions", null), new MethodChannel.Result() {
                    public void success(Object r) { pendingCancel.value = r; pendingCancel.latch.countDown(); }
                    public void error(String c, String m, Object d) { pendingCancel.errorCode = c; pendingCancel.latch.countDown(); }
                    public void notImplemented() { pendingCancel.latch.countDown(); }
                });
                check(act.lastRequestCode == AnkiChannelHandler.AD_PERM_REQUEST && act.lastRequestCode != 0,
                    "must use non-zero AD_PERM_REQUEST");
                // Wrong requestCode ignored
                check(!handler.onRequestPermissionsResult(0, new String[0], new int[0]), "wrong requestCode must return false");
                // Empty arrays -> cancelled -> denied
                check(handler.onRequestPermissionsResult(AnkiChannelHandler.AD_PERM_REQUEST, new String[0], new int[0]),
                    "empty callback for pending request must be consumed");
                check("denied".equals(pendingCancel.value),
                    "cancelled empty callback must return denied, NEVER permanently_denied: " + pendingCancel.value);

                // 7) Mismatched permission name -> denied (not permanently_denied)
                CallOutcome pendingMismatch = new CallOutcome();
                handler.handler().onMethodCall(new MethodCall("requestAnkidroidPermissions", null), new MethodChannel.Result() {
                    public void success(Object r) { pendingMismatch.value = r; pendingMismatch.latch.countDown(); }
                    public void error(String c, String m, Object d) { pendingMismatch.errorCode = c; pendingMismatch.latch.countDown(); }
                    public void notImplemented() { pendingMismatch.latch.countDown(); }
                });
                check(handler.onRequestPermissionsResult(
                    AnkiChannelHandler.AD_PERM_REQUEST,
                    new String[] {AnkiDroidTarget.permissionFor(MAIN_PKG)},
                    new int[] {PackageManager.PERMISSION_GRANTED}), "mismatched perm consumed");
                check("denied".equals(pendingMismatch.value), "mismatched permission must not grant: " + pendingMismatch.value);

                // 8) Rationale true -> denied; rationale false -> permanently_denied; granted -> granted
                act.rationalePermissions.add(perm);
                CallOutcome deniedOnce = new CallOutcome();
                handler.handler().onMethodCall(new MethodCall("requestAnkidroidPermissions", null), new MethodChannel.Result() {
                    public void success(Object r) { deniedOnce.value = r; deniedOnce.latch.countDown(); }
                    public void error(String c, String m, Object d) { deniedOnce.errorCode = c; deniedOnce.latch.countDown(); }
                    public void notImplemented() { deniedOnce.latch.countDown(); }
                });
                handler.onRequestPermissionsResult(AnkiChannelHandler.AD_PERM_REQUEST, new String[] {perm}, new int[] {PackageManager.PERMISSION_DENIED});
                check("denied".equals(deniedOnce.value), "rationale=true must return denied");

                act.rationalePermissions.clear();
                CallOutcome permDenied = new CallOutcome();
                handler.handler().onMethodCall(new MethodCall("requestAnkidroidPermissions", null), new MethodChannel.Result() {
                    public void success(Object r) { permDenied.value = r; permDenied.latch.countDown(); }
                    public void error(String c, String m, Object d) { permDenied.errorCode = c; permDenied.latch.countDown(); }
                    public void notImplemented() { permDenied.latch.countDown(); }
                });
                handler.onRequestPermissionsResult(AnkiChannelHandler.AD_PERM_REQUEST, new String[] {perm}, new int[] {PackageManager.PERMISSION_DENIED});
                check("permanently_denied".equals(permDenied.value), "rationale=false on explicit denial must return permanently_denied");

                // 9) Exception during requestPermissions clears pending state
                act.requestPermissionThrow = new SecurityException("boom");
                CallOutcome threwOut = invoke(handler, "requestAnkidroidPermissions", null);
                check("PERMISSION_REQUEST_FAILED".equals(threwOut.errorCode), "exception must complete Result with error");
                act.requestPermissionThrow = null;

                // Subsequent request succeeds cleanly (pending was cleared)
                CallOutcome grantedOut = new CallOutcome();
                handler.handler().onMethodCall(new MethodCall("requestAnkidroidPermissions", null), new MethodChannel.Result() {
                    public void success(Object r) { grantedOut.value = r; grantedOut.latch.countDown(); }
                    public void error(String c, String m, Object d) { grantedOut.errorCode = c; grantedOut.latch.countDown(); }
                    public void notImplemented() { grantedOut.latch.countDown(); }
                });
                act.grantedPermissions.add(perm);
                handler.onRequestPermissionsResult(AnkiChannelHandler.AD_PERM_REQUEST, new String[] {perm}, new int[] {PackageManager.PERMISSION_GRANTED});
                check("granted".equals(grantedOut.value), "granted callback must return granted");
                break;
            }
            case "null-guards-and-storage-not-configured-code": {
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                FakeActivity act = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                kuma.returnNullNotesV2 = true;
                kuma.failDeckInsert = true;
                act.register(kuma, 2);
                act.grantedPermissions.add(AnkiDroidTarget.permissionFor(KUMA3_PKG));
                AnkiChannelHandler handler = new AnkiChannelHandler(act);

                // checkForDuplicates null response must fail cleanly, not NPE or return false
                Map<String, Object> dupArgs = new HashMap<>();
                dupArgs.put("models", new ArrayList<>(Collections.singletonList("Lapis")));
                dupArgs.put("key", "猫");
                CallOutcome dup = invoke(handler, "checkForDuplicates", dupArgs);
                check("DUPE_CHECK_FAILED".equals(dup.errorCode), "null duplicate query must return DUPE_CHECK_FAILED, got " + dup.errorCode + "/" + dup.value);

                // addNote deck creation returning null must return ADD_NOTE_FAILED, not NPE
                Map<String, Object> addArgs = new HashMap<>();
                addArgs.put("model", "Lapis");
                addArgs.put("deck", "BrandNewDeck");
                addArgs.put("fields", new ArrayList<>(Arrays.asList("猫", "cat")));
                CallOutcome add = invoke(handler, "addNote", addArgs);
                check("ADD_NOTE_FAILED".equals(add.errorCode), "failed deck creation must return ADD_NOTE_FAILED, got " + add.errorCode);

                // providerErrorCode classifies storage-not-configured
                check("ANKI_COLLECTION_UNAVAILABLE".equals(
                    AnkiChannelHandler.providerErrorCode(new IllegalStateException("AnkiDroid storage is not configured"))),
                    "storage not configured must map to ANKI_COLLECTION_UNAVAILABLE");
                break;
            }
            case "stale-note-id-blocked-after-target-switch": {
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                FakeActivity act = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                FakeCollection debug = new FakeCollection(DEBUG_PKG, "d_");
                // Both collections share nextNoteId = 900L and seeded note 900L in debug!
                debug.noteMid.put(900L, SHARED_MODEL_ID);
                debug.noteFlds.put(900L, "d_precious\u001fd_original_meaning");
                debug.noteTags.put(900L, "keep");
                act.register(kuma, 2);
                act.register(debug, 2);
                act.grantedPermissions.add(AnkiDroidTarget.permissionFor(KUMA3_PKG));
                act.grantedPermissions.add(AnkiDroidTarget.permissionFor(DEBUG_PKG));

                AnkiChannelHandler handler = new AnkiChannelHandler(act);
                Map<String, Object> pickKuma = new HashMap<>();
                pickKuma.put("package", KUMA3_PKG);
                check(invoke(handler, "setAnkiApp", pickKuma).errorCode == null, "pick kuma");

                // Mine a note in kuma3 -> gets noteId 900L (owned by kuma3)
                Map<String, Object> addArgs = new HashMap<>();
                addArgs.put("model", "Lapis");
                addArgs.put("deck", "k_Deck");
                addArgs.put("fields", new ArrayList<>(Arrays.asList("k_word", "k_meaning")));
                CallOutcome added = invoke(handler, "addNote", addArgs);
                check(Long.valueOf(900L).equals(added.value), "expected noteId 900L, got " + added.value);

                // Switch active target to debug (which ALSO has note 900L!)
                Map<String, Object> pickDebug = new HashMap<>();
                pickDebug.put("package", DEBUG_PKG);
                check(invoke(handler, "setAnkiApp", pickDebug).errorCode == null, "pick debug");

                // Stale updateNoteFields(900L) MUST fail and leave debug's 900L untouched!
                Map<String, Object> updArgs = new HashMap<>();
                updArgs.put("noteId", 900L);
                Map<String, String> overwrite = new HashMap<>();
                overwrite.put("Word", "CORRUPTED");
                updArgs.put("fieldValues", overwrite);
                updArgs.put("clearUnspecified", Boolean.TRUE);
                CallOutcome staleUpd = invoke(handler, "updateNoteFields", updArgs);
                check("UPDATE_NOTE_FAILED".equals(staleUpd.errorCode),
                    "stale cross-target update must fail, got " + staleUpd.errorCode);
                check("d_precious\u001fd_original_meaning".equals(debug.noteFlds.get(900L)),
                    "debug note 900L was corrupted: " + debug.noteFlds.get(900L));

                // Stale deleteNote(900L), notesInfo(900L), and openNote(900L) MUST refuse!
                Map<String, Object> idArg = new HashMap<>();
                idArg.put("noteId", 900L);
                CallOutcome staleDel = invoke(handler, "deleteNote", idArg);
                check(staleDel.errorCode != null && debug.noteFlds.containsKey(900L),
                    "stale cross-target delete must fail and keep debug note");
                CallOutcome staleInfo = invoke(handler, "notesInfo", idArg);
                check(staleInfo.errorCode == null && staleInfo.value == null,
                    "stale cross-target notesInfo must return null");
                CallOutcome staleOpen = invoke(handler, "openNote", idArg);
                check(Boolean.FALSE.equals(staleOpen.value) && act.startedIntents.isEmpty(),
                    "stale cross-target openNote must return false");

                // Once debug's 900L is legitimately discovered via findNotesByContent on debug,
                // updating it on debug succeeds!
                Map<String, Object> findArgs = new HashMap<>();
                findArgs.put("models", new ArrayList<>(Collections.singletonList("Lapis")));
                findArgs.put("key", "d_precious");
                CallOutcome found = invoke(handler, "findNotesByContent", findArgs);
                check(found.errorCode == null && ((List<?>) found.value).size() == 1,
                    "findNotesByContent on debug should find 900L");
                overwrite.put("Word", "d_precious_v2");
                CallOutcome validUpd = invoke(handler, "updateNoteFields", updArgs);
                check(validUpd.errorCode == null, "update after discovery on debug must succeed: " + validUpd.errorMessage);
                check(debug.noteFlds.get(900L).startsWith("d_precious_v2\u001f"),
                    "debug note 900L should now be updated");
                break;
            }
            case "aux-process-single-ipc-and-off-main-thread": {
                FakeActivity mainProc = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                mainProc.register(kuma, 2);
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                check(AnkiTargetAccess.setPreferredPackage(mainProc, KUMA3_PKG), "main set kuma");

                FakeActivity popupProc = new FakeActivity();
                popupProc.register(kuma, 2);
                popupProc.mainProcessPeer = mainProc;
                popupProc.grantedPermissions.add(AnkiDroidTarget.permissionFor(KUMA3_PKG));
                JavaCrashCapture.overrideProcessName = "app.fushi.reader:popup";

                AnkiChannelHandler popupHandler = new AnkiChannelHandler(popupProc, null);

                // 1) addNote must resolve target via IPC EXACTLY ONCE (not per lookup step)
                popupProc.targetStateIpcMethods.clear();
                popupProc.targetStateIpcThreads.clear();
                Map<String, Object> addArgs = new HashMap<>();
                addArgs.put("model", "Lapis");
                addArgs.put("deck", "k_Deck");
                addArgs.put("fields", new ArrayList<>(Arrays.asList("k_new", "meaning")));
                CallOutcome addRes = invoke(popupHandler, "addNote", addArgs);
                check(addRes.errorCode == null && addRes.value instanceof Long, "aux addNote failed: " + addRes.errorMessage);
                check(popupProc.targetStateIpcMethods.size() == 1,
                    "addNote must perform exactly 1 target-state IPC, got " + popupProc.targetStateIpcMethods.size());
                check("fushi-anki-provider".equals(popupProc.targetStateIpcThreads.get(0)),
                    "addNote IPC must run off main thread, ran on " + popupProc.targetStateIpcThreads.get(0));

                // 2) hasAnkidroidPermission, openNote, requestAnkidroidPermissions run IPC off main thread in aux process
                for (String method : Arrays.asList("hasAnkidroidPermission", "openNote", "requestAnkidroidPermissions")) {
                    popupProc.targetStateIpcThreads.clear();
                    Map<String, Object> mArgs = "openNote".equals(method)
                        ? Collections.singletonMap("noteId", SHARED_NOTE_ID)
                        : null;
                    CallOutcome out = invoke(popupHandler, method, mArgs);
                    check(out.errorCode == null, method + " failed: " + out.errorMessage);
                    check(popupProc.targetStateIpcThreads.size() == 1
                            && "fushi-anki-provider".equals(popupProc.targetStateIpcThreads.get(0)),
                        method + " IPC must run on fushi-anki-provider, got " + popupProc.targetStateIpcThreads);
                }
                break;
            }
            case "nfc-reading-filter-and-incomplete-model-retry": {
                JavaCrashCapture.overrideProcessName = "app.fushi.reader";
                FakeActivity act = new FakeActivity();
                FakeCollection kuma = new FakeCollection(KUMA3_PKG, "k_");
                // Add a note with NFC reading "が" (U+304C) in field index 1
                kuma.noteMid.put(777L, SHARED_MODEL_ID);
                kuma.noteFlds.put(777L, "画\u001f\u304c");
                kuma.noteTags.put(777L, "fushi");
                act.register(kuma, 2);
                act.grantedPermissions.add(AnkiDroidTarget.permissionFor(KUMA3_PKG));
                AnkiChannelHandler handler = new AnkiChannelHandler(act);

                // Query with NFD reading "か\u3099" -> both checkForDuplicates & findNotesByContent must match!
                Map<String, Object> qArgs = new HashMap<>();
                qArgs.put("models", new ArrayList<>(Collections.singletonList("Lapis")));
                qArgs.put("key", "画");
                qArgs.put("reading", "\u304b\u3099");
                qArgs.put("readingFieldIndices", new ArrayList<>(Collections.singletonList(1)));
                CallOutcome dupRes = invoke(handler, "checkForDuplicates", qArgs);
                check(Boolean.TRUE.equals(dupRes.value), "checkForDuplicates must match NFC/NFD reading");
                CallOutcome contentRes = invoke(handler, "findNotesByContent", qArgs);
                check(contentRes.errorCode == null && ((List<?>) contentRes.value).size() == 1,
                    "findNotesByContent must match NFC/NFD reading: " + contentRes.value);

                // createNoteType: template update fails on 1st attempt -> CREATE_MODEL_FAILED;
                // retry repairs template 0 and returns true (created); 3rd call returns false (already existed)
                // without overwriting templates!
                kuma.failTemplateUpdateOnce = true;
                Map<String, Object> createArgs = new HashMap<>();
                createArgs.put("noteTypeName", "FreshLapis");
                createArgs.put("noteTypeFields", new ArrayList<>(Arrays.asList("Word", "Reading")));
                createArgs.put("cardName", "Recognition");
                createArgs.put("front", "{{Word}}");
                createArgs.put("back", "{{Reading}}");
                createArgs.put("css", ".card {}");
                CallOutcome firstTry = invoke(handler, "createNoteType", createArgs);
                check("CREATE_MODEL_FAILED".equals(firstTry.errorCode),
                    "first attempt with failed template must return CREATE_MODEL_FAILED, got " + firstTry.errorCode);
                check("{{placeholder}}".equals(kuma.modelTemplates.get(500L).get(0)[1]),
                    "failed model should still have placeholder template before retry");

                CallOutcome retry = invoke(handler, "createNoteType", createArgs);
                check(retry.errorCode == null && Boolean.TRUE.equals(retry.value),
                    "retry must repair incomplete model and return true, got " + retry.value + "/" + retry.errorCode);
                check("{{Word}}".equals(kuma.modelTemplates.get(500L).get(0)[1])
                        && "{{Reading}}".equals(kuma.modelTemplates.get(500L).get(0)[2]),
                    "retry must write real templates into repaired model");

                // 3rd call on now-complete model returns false and does not clobber user edits
                kuma.modelTemplates.get(500L).get(0)[1] = "{{UserCustomFront}}";
                CallOutcome third = invoke(handler, "createNoteType", createArgs);
                check(third.errorCode == null && Boolean.FALSE.equals(third.value),
                    "complete model must return false (already existed)");
                check("{{UserCustomFront}}".equals(kuma.modelTemplates.get(500L).get(0)[1]),
                    "complete model templates must not be clobbered");
                break;
            }
            default:
                throw new IllegalArgumentException(scenario);
        }
        System.out.println("PASS " + scenario);
    }
}
''',
};
