package app.fushi.reader;

import android.content.Context;
import android.database.Cursor;
import android.database.DatabaseUtils;
import android.database.sqlite.SQLiteDatabase;
import android.media.AudioAttributes;
import android.media.MediaMetadataRetriever;
import android.media.MediaPlayer;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import app.fushi.reader.constants.ChannelNames;
import app.fushi.reader.constants.FushiEngineChannels;
import app.fushi.reader.constants.FushiEngineChannels.TtsMethodHandler;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class TtsChannelHandler implements FushiEngineChannels.TtsMethodHandler {

    // BUG-3740：不再要求 Activity。本 handler 既挂在主 Activity 的引擎上，也挂在
    // `:popup` 进程的 app 外查词引擎上（[FloatingDictPluginRegistrant]，那里只有
    // applicationContext）。它对 Context 的用法只有 TextToSpeech 与 getCacheDir，
    // 主线程回帖改走 [mainHandler]。
    private final Context context;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    // 系统语音（TextToSpeech）：引擎 / 声音选择、按引擎切换实例、请求排队都在
    // [SystemTtsController]。实例懒建——`:popup` 进程也挂着本 handler，多数时候用不到。
    private final SystemTtsController systemTts;
    // 复用单个 MediaPlayer 实例（reset() 重置而非 new）以省去每次 new 的分配 +
    // 状态机重建开销（TODO-744）。所有 play/stop 入口都跑在 method-channel 的
    // 主线程上，天然串行，无需额外锁。
    private MediaPlayer mediaPlayer;
    // 每次 play/stop 自增；prepareAsync/completion/error 回调对比提交时的世代，
    // 让被后续播放/停止取代的旧回调直接 bail，不误动已复用的 player。
    private int playGeneration = 0;
    // 当前这一次 playUrl/playFile 还没答复的 result。答复的语义是「真的开始播了」：
    // 远端源 prepareAsync 要等 onPrepared 里 start 成功才回 true，onError / 被下一次
    // 播放或 stop 取代时回 false（BUG-3311 审查：以前 prepareAsync 一返回就回 true，
    // 404 / 断网 / 解码不支持全被当成成功，弹窗不回落也不提示）。只经
    // [finishPendingPlay] 答复，保证每个 result 恰好答复一次。
    private MethodChannel.Result pendingPlayResult;
    private final List<SQLiteDatabase> localAudioDbs = new ArrayList<>();
    private final List<String> localAudioDbPaths = new ArrayList<>();
    // 与 localAudioDbs 同 index 对齐：每库启用子来源的优先级序（首=最高）。
    // 空 list = 该库不限制（全启用、DB 自然序），兼容无配置的旧库。
    private final List<List<String>> localAudioDbOrders = new ArrayList<>();
    private final Object dbLock = new Object();
    private final ExecutorService ioExecutor = Executors.newFixedThreadPool(2);
    private final ExecutorService dbSetupExecutor = Executors.newSingleThreadExecutor();
    private volatile Future<?> indexFuture;

    public TtsChannelHandler(Context context) {
        this.context = context;
        this.systemTts = new SystemTtsController(context);
    }

    /**
     * 拿到生成代码（{@link FushiEngineChannels}）按清单名建好的 tts 通道，交回本 handler；
     * 方法分发由清单生成，清单外的方法一律 notImplemented。
     */
    @NonNull
    public TtsMethodHandler attach(@NonNull MethodChannel channel) {
        // 本 handler 挂在 Activity 上、每次 onCreate 新建且本地音频库列表为空，而引擎
        // 被 audio_service 缓存、比 Activity 活得久：Dart 只在 initialise() 推过一次
        // 库配置。挂上后主动通知 Dart 重推（TtsChannel.onNativeHandlerAttached，
        // BUG-3439）；Dart 还没装监听时消息由 ChannelBuffers 暂存。Dart 的回推是之后才
        // 到的平台消息，届时生成代码已把本 handler 挂上。
        channel.invokeMethod(ChannelNames.TtsMethods.NATIVE_HANDLER_ATTACHED, null);
        return this;
    }

    @Override
    public void ttsTtsToFile(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleTtsToFile(call, result);
    }

    @Override
    public void ttsGetEngines(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        result.success(systemTts.listEngines());
    }

    @Override
    public void ttsGetVoices(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        systemTts.listVoices(call.argument("engine"), result);
    }

    @Override
    public void ttsStop(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleStop(result);
    }

    @Override
    public void ttsPlayUrl(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handlePlayUrl(call, result);
    }

    @Override
    public void ttsPlayFile(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handlePlayFile(call, result);
    }

    @Override
    public void ttsSetLocalAudioDb(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleSetLocalAudioDb(call, result);
    }

    @Override
    public void ttsQueryLocalAudio(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleQueryLocalAudio(call, result);
    }

    @Override
    public void ttsListLocalAudioSources(
            @NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleListLocalAudioSources(call, result);
    }

    @Override
    public void ttsExtractLocalAudio(
            @NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleExtractLocalAudio(call, result);
    }

    @Override
    public void ttsExtractEmbeddedCover(
            @NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        handleExtractEmbeddedCover(call, result);
    }

    public void destroy() {
        dbSetupExecutor.shutdown();
        try {
            dbSetupExecutor.awaitTermination(12, TimeUnit.SECONDS);
        } catch (InterruptedException ignored) {}
        synchronized (dbLock) {
            closeAllAudioDbsLocked();
        }
        ioExecutor.shutdownNow();
        // 让在途回调失效后再释放唯一实例（最终拆除，不再复用）。
        playGeneration++;
        finishPendingPlay(false);
        if (mediaPlayer != null) {
            mediaPlayer.release();
            mediaPlayer = null;
        }
        systemTts.destroy();
    }

    /**
     * 合成到文件（实现见 [SystemTtsController#synthesize]）。engine 为空 = 系统默认引擎；
     * voice 为空 = 按 languageTag 挑（null = 引擎默认语言）。
     */
    private void handleTtsToFile(MethodCall call, MethodChannel.Result result) {
        String text = call.argument("text");
        String outputPath = call.argument("outputPath");
        if (text == null || text.isEmpty() || outputPath == null) {
            result.error("INVALID_ARGUMENT", "text and outputPath are required", null);
            return;
        }
        systemTts.synthesize(text, call.argument("languageTag"), call.argument("engine"),
                call.argument("voice"), outputPath, result);
    }

    private void handleStop(MethodChannel.Result result) {
        systemTts.stop();
        // 让任何在途的 prepareAsync/completion 回调失效，再 reset() 回 Idle 复用，
        // 不 release（实例留到 destroy 才释放）。
        playGeneration++;
        // 还在 prepare 的那一次被 stop 取代：它从未出声，调用方拿 false。
        finishPendingPlay(false);
        if (mediaPlayer != null) {
            try {
                mediaPlayer.reset();
            } catch (IllegalStateException e) {
                android.util.Log.w("fushi-audio", "stop reset failed", e);
            }
        }
        result.success(true);
    }

    private void handlePlayUrl(MethodCall call, MethodChannel.Result result) {
        String url = call.argument("url");
        startPlayback(url, readVolume(call), true, "playUrl", result);
    }

    private void handlePlayFile(MethodCall call, MethodChannel.Result result) {
        String filePath = call.argument("path");
        startPlayback(filePath, readVolume(call), false, "playFile", result);
    }

    /// 复用单个 MediaPlayer：reset() 回 Idle 而非 new + release，状态机走
    /// reset→setDataSource→prepare(Async)→start。每次自增 playGeneration，回调
    /// 比对世代后才动 player，使被后续播放/停止取代的旧回调直接 bail（TODO-744）。
    /// [async] = true 用 prepareAsync（远程 URL），false 用同步 prepare（本地文件）。
    /// [result] 答复「是否真的开始播放」：async 时推迟到 onPrepared 里 start 成功
    /// （true）或 onError / 被取代（false），见 [pendingPlayResult]。
    private void startPlayback(String dataSource, float volume, boolean async,
                               String tag, MethodChannel.Result result) {
        if (dataSource == null || dataSource.isEmpty()) {
            result.success(false);
            return;
        }
        final int generation = ++playGeneration;
        // 上一次还在 prepare 就被本次取代：它从未出声，先给它答 false。
        finishPendingPlay(false);
        pendingPlayResult = result;
        try {
            MediaPlayer mp = ensureMediaPlayer();
            // Idle 状态（new / reset 后）：可安全设置 attributes / dataSource。
            mp.reset();
            mp.setAudioAttributes(
                new AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build());
            mp.setDataSource(dataSource);
            mp.setVolume(volume, volume);
            mp.setOnPreparedListener(p -> {
                // 被取代则不要 start（player 可能已被下一次播放重置）。
                // 被取代者的 result 已在取代时答过 false。
                if (generation != playGeneration) return;
                try {
                    p.start();
                    finishPendingPlay(true);
                } catch (IllegalStateException e) {
                    android.util.Log.w("fushi-audio", tag + " start failed", e);
                    resetMediaPlayerQuietly();
                    finishPendingPlay(false);
                }
            });
            // 播完不 release，reset() 回 Idle 留待下次复用（仅当世代未变）。
            mp.setOnCompletionListener(p -> {
                if (generation != playGeneration) return;
                resetMediaPlayerQuietly();
            });
            mp.setOnErrorListener((p, what, extra) -> {
                // 出错后 player 进入 Error 态，必须 reset() 才能再次复用。
                if (generation == playGeneration) {
                    android.util.Log.w("fushi-audio",
                        tag + " error what=" + what + " extra=" + extra);
                    resetMediaPlayerQuietly();
                    // prepare 阶段出错（404 / 断网 / 不支持的编码）= 从未开播：答 false，
                    // 弹窗据此回落 <audio> 并在仍失败时提示。已开播后的出错 result
                    // 早已答过 true，这里是 no-op。
                    finishPendingPlay(false);
                }
                return true;
            });
            if (async) {
                // 答复推迟到 onPrepared / onError。
                mp.prepareAsync();
            } else {
                mp.prepare();
                // 同步 prepare 返回即 Prepared，回调不会触发，这里直接 start。
                mp.start();
                finishPendingPlay(true);
            }
        } catch (Exception e) {
            android.util.Log.w("fushi-audio", tag + " failed", e);
            // 失败后把 player 拉回干净的 Idle 态，避免污染下次复用。
            resetMediaPlayerQuietly();
            finishPendingPlay(false);
        }
    }

    /// 答复当前在途的那一次播放（若还没答复过）并清空，保证每个 result 恰好答复
    /// 一次。只在主线程调用（method-channel 入口与 MediaPlayer 回调都在主 Looper）。
    private void finishPendingPlay(boolean started) {
        MethodChannel.Result pending = pendingPlayResult;
        pendingPlayResult = null;
        if (pending != null) pending.success(started);
    }

    /// 懒创建唯一的 MediaPlayer 实例（仅在主线程调用）。
    private MediaPlayer ensureMediaPlayer() {
        if (mediaPlayer == null) {
            mediaPlayer = new MediaPlayer();
        }
        return mediaPlayer;
    }

    /// 把 player 重置回 Idle，吞掉任何 IllegalState（实例保留以供复用）。
    private void resetMediaPlayerQuietly() {
        if (mediaPlayer == null) return;
        try {
            mediaPlayer.reset();
        } catch (IllegalStateException e) {
            android.util.Log.w("fushi-audio", "reset failed", e);
        }
    }

    private float readVolume(MethodCall call) {
        Number raw = call.argument("volume");
        if (raw == null) return 1.0f;
        return Math.max(0.0f, Math.min(1.0f, raw.floatValue()));
    }

    private void handleSetLocalAudioDb(MethodCall call, MethodChannel.Result result) {
        List<String> dbPaths = call.argument("paths");
        if (dbPaths == null) dbPaths = new ArrayList<>();
        final List<String> paths = dbPaths;

        // path -> 启用子来源优先级序。来自 'dbConfigs'；缺省空表示该库不限制。
        final Map<String, List<String>> orderByPath = new HashMap<>();
        List<Map<String, Object>> dbConfigs = call.argument("dbConfigs");
        if (dbConfigs != null) {
            for (Map<String, Object> cfg : dbConfigs) {
                if (cfg == null) continue;
                Object p = cfg.get("path");
                Object o = cfg.get("order");
                if (!(p instanceof String)) continue;
                List<String> order = new ArrayList<>();
                if (o instanceof List) {
                    for (Object s : (List<?>) o) {
                        if (s instanceof String) order.add((String) s);
                    }
                }
                orderByPath.put((String) p, order);
            }
        }

        dbSetupExecutor.execute(() -> {
            synchronized (dbLock) {
                closeAllAudioDbsLocked();

                final List<String> indexTargets = new ArrayList<>();
                for (String dbPath : paths) {
                    // BUG-2265: Dart queries by configured enabled-source index.
                    // Missing/broken databases must keep their slot; compacting
                    // the list would query a different source at the same index.
                    final int slot = localAudioDbs.size();
                    localAudioDbs.add(null);
                    localAudioDbPaths.add(dbPath);
                    List<String> order = orderByPath.get(dbPath);
                    localAudioDbOrders.add(order != null ? order : new ArrayList<>());
                    if (dbPath == null || dbPath.isEmpty()) continue;
                    try {
                        File dbFile = new File(dbPath);
                        if (!dbFile.exists()) {
                            android.util.Log.w("fushi-audio",
                                "DB not found, skipping: " + dbPath);
                            continue;
                        }
                        // BUG-1667：查询路径只读，先按只读开。引用模式（BUG-483）下这是
                        // **用户的原始 android.db**，选了「不复制」的用户显然也不想被我们
                        // 写（OPEN_READWRITE + WAL 会改库头并在旁边落 -wal/-shm）。
                        // 只读开失败（介质只读 / 已是 WAL 但拿不到 -shm 等）再回退到原来的
                        // 读写开法——功能永远不比改前差。
                        SQLiteDatabase db;
                        try {
                            db = SQLiteDatabase.openDatabase(
                                dbPath, null,
                                SQLiteDatabase.OPEN_READONLY
                                    | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
                        } catch (Exception readOnlyFailure) {
                            android.util.Log.w("fushi-audio",
                                "read-only open failed, falling back to rw: " + dbPath,
                                readOnlyFailure);
                            db = SQLiteDatabase.openDatabase(
                                dbPath, null,
                                SQLiteDatabase.OPEN_READWRITE
                                    | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
                            db.enableWriteAheadLogging();
                        }
                        localAudioDbs.set(slot, db);
                        indexTargets.add(dbPath);
                    } catch (Exception e) {
                        android.util.Log.e("fushi-audio",
                            "Failed to open DB: " + dbPath, e);
                    }
                }

                indexFuture = ioExecutor.submit(() -> {
                    for (String path : indexTargets) {
                        ensureQueryIndexes(path);
                    }
                });
                mainHandler.post(() -> result.success(true));
            }
        });
    }

    /** 查询路径需要的两条索引：表名 + 列（顺序即索引列序）。 */
    private static final String[][] QUERY_INDEX_SPECS = {
        {"idx_entries_expr_read", "entries", "expression", "reading"},
        {"idx_android_file_source", "android", "file", "source"},
    };

    /**
     * 绑定期补齐 [dbPath] 缺失的查询索引。
     *
     * BUG-1667：旧实现无条件 `CREATE INDEX IF NOT EXISTS`，而它只按**索引名**判存在。
     * Yomitan 本地音频服务器导出的 android.db 自带的等价索引叫 `idx_expr_reading` /
     * `idx_android`（实测真库两条都有），名字对不上就照建一遍完全重复的索引。改成按
     * 「有没有等价索引（现有索引的前缀列 == 目标列）」判：真库常见情形下一条都不建，
     * 连写句柄都不开——引用模式下那是用户的原始文件。
     *
     * 与 Dart 侧 `LocalAudioDb.ensureIndexes` 同一判据，两端保持一致。
     */
    private void ensureQueryIndexes(String dbPath) {
        SQLiteDatabase probe = null;
        List<String[]> missing = new ArrayList<>();
        try {
            probe = SQLiteDatabase.openDatabase(
                dbPath, null,
                SQLiteDatabase.OPEN_READONLY | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
            for (String[] spec : QUERY_INDEX_SPECS) {
                String[] columns = new String[spec.length - 2];
                System.arraycopy(spec, 2, columns, 0, columns.length);
                if (!hasEquivalentIndex(probe, spec[1], columns)) {
                    missing.add(spec);
                }
            }
        } catch (Exception e) {
            // 连只读都开不了：退回改前的行为——照旧尝试建全部索引。这条兜底只在
            // 「我们读都读不了」时才走，而那正是旧实现同样会去开 readWrite 的场景，
            // 故不会比改前更差。
            android.util.Log.w("fushi-audio", "index probe failed: " + dbPath, e);
            missing.clear();
            for (String[] spec : QUERY_INDEX_SPECS) missing.add(spec);
        } finally {
            if (probe != null) {
                try { probe.close(); } catch (Exception ignored) { }
            }
        }
        if (missing.isEmpty()) return;

        SQLiteDatabase writable = null;
        try {
            writable = SQLiteDatabase.openDatabase(
                dbPath, null,
                SQLiteDatabase.OPEN_READWRITE | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
            for (String[] spec : missing) {
                StringBuilder columns = new StringBuilder();
                for (int i = 2; i < spec.length; i++) {
                    if (i > 2) columns.append(", ");
                    columns.append(spec[i]);
                }
                try {
                    writable.execSQL("CREATE INDEX IF NOT EXISTS " + spec[0]
                        + " ON " + spec[1] + "(" + columns + ")");
                } catch (Exception e) {
                    // 目标表不存在等：建不了不致命，不牵连另一条。
                    android.util.Log.w("fushi-audio", "Index creation skipped", e);
                }
            }
        } catch (Exception e) {
            android.util.Log.w("fushi-audio", "Index creation skipped: " + dbPath, e);
        } finally {
            if (writable != null) {
                try { writable.close(); } catch (Exception ignored) { }
            }
        }
    }

    /**
     * [table] 上是否已存在能服务 `WHERE col0=? AND col1=?` 的索引：某个现有索引的
     * **前缀列**恰好等于 [columns]。前缀即可——`(a,b,c)` 上的索引服务 `a=? AND b=?`
     * 与专门的 `(a,b)` 索引等效。部分索引（partial）只覆盖部分行故排除；表达式索引
     * 的 `PRAGMA index_info` 列名为 null，与任何列名都不相等，自然不匹配。
     */
    private static boolean hasEquivalentIndex(
            SQLiteDatabase db, String table, String[] columns) {
        Cursor indexes = null;
        try {
            indexes = db.rawQuery("PRAGMA index_list(" + table + ")", null);
            int nameCol = indexes.getColumnIndex("name");
            int partialCol = indexes.getColumnIndex("partial");
            if (nameCol < 0) return false;
            while (indexes.moveToNext()) {
                if (partialCol >= 0 && indexes.getInt(partialCol) != 0) continue;
                String indexName = indexes.getString(nameCol);
                if (indexName == null) continue;
                if (indexMatchesPrefix(db, indexName, columns)) return true;
            }
        } catch (Exception e) {
            // 表不存在 / PRAGMA 失败：按「没有等价索引」处理，交给建索引路径。
            return false;
        } finally {
            if (indexes != null) {
                try { indexes.close(); } catch (Exception ignored) { }
            }
        }
        return false;
    }

    private static boolean indexMatchesPrefix(
            SQLiteDatabase db, String indexName, String[] columns) {
        Cursor info = null;
        try {
            info = db.rawQuery(
                "PRAGMA index_info(" + DatabaseUtils.sqlEscapeString(indexName) + ")",
                null);
            if (info.getCount() < columns.length) return false;
            int nameCol = info.getColumnIndex("name");
            if (nameCol < 0) return false;
            for (int i = 0; i < columns.length; i++) {
                if (!info.moveToNext()) return false;
                // 表达式索引的列名为 null → 与任何列名都不相等。
                if (!columns[i].equals(info.getString(nameCol))) return false;
            }
            return true;
        } catch (Exception e) {
            return false;
        } finally {
            if (info != null) {
                try { info.close(); } catch (Exception ignored) { }
            }
        }
    }

    /// 本地音频库「读音命中」查询：读音相同 **或该行没有读音** 都算命中（与 Yomitan
    /// 本地音频服务器同一语义），精确读音行排在无读音行前，同级按库内顺序。
    /// local-audio-yomichan 的库里 forvo 行 reading 全是 NULL；旧写法
    /// `reading = ?` 让别的子来源只要有一行精确命中，forvo 就整体出局、回落也不
    /// 触发（应用内反馈 Dd9HikrfRx：日语词永远出不了 Forvo）。一行都没命中才回落到
    /// 只按 expression 查。与 Dart 侧 LocalAudioDb 逐字相同（守卫
    /// local_audio_null_reading_query_guard_test 比对）。
    private static final String LOCAL_AUDIO_READING_MATCH_SQL =
        "SELECT file, source FROM entries "
            + "WHERE expression = ? AND (reading = ? OR reading IS NULL) "
            + "ORDER BY reading IS NULL, rowid";

    /// 查一个词形在 entries 里的候选行：读音为空不按读音过滤；否则先走
    /// [LOCAL_AUDIO_READING_MATCH_SQL]，一行都没命中才回落到只按词形
    /// （与 Dart LocalAudioDb._queryMetas 同语义）。返回的游标由调用方关闭。
    private static Cursor queryLocalAudioEntries(
            SQLiteDatabase db, String expression, String reading, String limit) {
        if (reading != null && !reading.isEmpty()) {
            Cursor cursor = db.rawQuery(LOCAL_AUDIO_READING_MATCH_SQL + limit,
                new String[]{expression, reading});
            if (cursor.moveToFirst()) return cursor;
            cursor.close();
        }
        return db.rawQuery(
            "SELECT file, source FROM entries WHERE expression = ?" + limit,
            new String[]{expression});
    }

    /// 本地音频按词形查询时依次尝试的词形：原词、全小写、首字母大写、逐词首字母
    /// 大写、全大写，去重保序。与 Dart 侧 LocalAudioDb.expressionCaseCandidates
    /// 同一顺序（守卫 local_audio_null_reading_query_guard_test 比对）。英语词头
    /// 常带大写（Apple / English）而库多按小写收词；原词在前保住 Polish / polish
    /// 这类大小写不同读音也不同的词。无大小写的文字（日语）只有原词一项。
    static List<String> expressionCaseCandidates(String expression) {
        String lower = expression.toLowerCase(Locale.ROOT);
        String sentence = capitalizeFirst(lower);
        StringBuilder title = new StringBuilder();
        String[] words = lower.split(" ", -1);
        for (int w = 0; w < words.length; w++) {
            if (w > 0) title.append(' ');
            title.append(capitalizeFirst(words[w]));
        }
        LinkedHashSet<String> out = new LinkedHashSet<>();
        out.add(expression);
        out.add(lower);
        out.add(sentence);
        out.add(title.toString());
        out.add(expression.toUpperCase(Locale.ROOT));
        return new ArrayList<>(out);
    }

    private static String capitalizeFirst(String w) {
        if (w.isEmpty()) return w;
        return w.substring(0, 1).toUpperCase(Locale.ROOT) + w.substring(1);
    }

    private void handleQueryLocalAudio(MethodCall call, MethodChannel.Result result) {
        String expression = call.argument("expression");
        String reading = call.argument("reading");
        Integer dbIndexArg = call.argument("dbIndex");
        // 「选择音频源」菜单：只查 dbIndex 这一个库，回该库全部启用子来源命中的列表
        // （按子来源优先级排序，首项即单条查询会回的那条），与 Dart 侧
        // LocalAudioDb.queryMetaAll 同一语义。
        boolean all = Boolean.TRUE.equals(call.argument("all"));
        if (localAudioDbs.isEmpty() || expression == null) {
            result.success(all ? new ArrayList<Object>() : null);
            return;
        }
        if (all) {
            handleQueryLocalAudioAll(expression, reading,
                dbIndexArg != null ? dbIndexArg : 0, result);
            return;
        }
        ioExecutor.execute(() -> {
            synchronized (dbLock) {
                int start = (dbIndexArg != null) ? dbIndexArg : 0;
                int end = (dbIndexArg != null) ? dbIndexArg + 1 : localAudioDbs.size();
                for (int i = start; i < end && i < localAudioDbs.size(); i++) {
                    if (i < 0) continue;
                    SQLiteDatabase db = localAudioDbs.get(i);
                    if (db == null || !db.isOpen()) continue;
                    List<String> order = (i < localAudioDbOrders.size())
                        ? localAudioDbOrders.get(i) : null;
                    try {
                        // order 为空走快路径（LIMIT 1）；非空要取全部候选行再按序挑。
                        boolean ordered = order != null && !order.isEmpty();
                        String limit = ordered ? "" : " LIMIT 1";
                        // 原词先试，一行都没有（或全被子来源过滤掉）才试大小写变体。
                        for (String candidate : expressionCaseCandidates(expression)) {
                            String[] picked;
                            try (Cursor cursor =
                                    queryLocalAudioEntries(db, candidate, reading, limit)) {
                                picked = pickByOrder(cursor, order);
                            }
                            if (picked != null) {
                                final int dbIndex = i;
                                Map<String, Object> info = new HashMap<>();
                                info.put("file", picked[0]);
                                info.put("source", picked[1]);
                                info.put("dbIndex", dbIndex);
                                new Handler(Looper.getMainLooper()).post(
                                    () -> result.success(info));
                                return;
                            }
                        }
                    } catch (Exception e) {
                        android.util.Log.w("fushi-audio",
                            "queryLocalAudio failed on DB " + i, e);
                    }
                }
                new Handler(Looper.getMainLooper()).post(() -> result.success(null));
            }
        });
    }

    private void handleQueryLocalAudioAll(
            String expression, String reading, int dbIndex, MethodChannel.Result result) {
        ioExecutor.execute(() -> {
            List<Map<String, Object>> out = new ArrayList<>();
            synchronized (dbLock) {
                SQLiteDatabase db = (dbIndex >= 0 && dbIndex < localAudioDbs.size())
                    ? localAudioDbs.get(dbIndex) : null;
                if (db != null && db.isOpen()) {
                    List<String> order = (dbIndex < localAudioDbOrders.size())
                        ? localAudioDbOrders.get(dbIndex) : null;
                    try {
                        // 同单条查询：原词先试，无启用来源命中才试大小写变体。
                        for (String candidate : expressionCaseCandidates(expression)) {
                            List<String[]> rows;
                            try (Cursor cursor =
                                    queryLocalAudioEntries(db, candidate, reading, "")) {
                                rows = sortByOrder(cursor, order);
                            }
                            if (rows.isEmpty()) continue;
                            for (String[] row : rows) {
                                Map<String, Object> info = new HashMap<>();
                                info.put("file", row[0]);
                                info.put("source", row[1]);
                                info.put("dbIndex", dbIndex);
                                out.add(info);
                            }
                            break;
                        }
                    } catch (Exception e) {
                        android.util.Log.w("fushi-audio",
                            "queryLocalAudio(all) failed on DB " + dbIndex, e);
                    }
                }
            }
            new Handler(Looper.getMainLooper()).post(() -> result.success(out));
        });
    }

    /// 全部候选行按 [order] 稳定排序：禁用 / 未列入的 source 跳过；order 为空保持库内顺序。
    /// 首项与 [pickByOrder] 的结果一致。
    private static List<String[]> sortByOrder(Cursor cursor, List<String> order) {
        List<String[]> rows = new ArrayList<>();
        if (cursor == null || !cursor.moveToFirst()) return rows;
        do {
            String file = cursor.getString(0);
            String source = cursor.getString(1);
            if (file == null || source == null) continue;
            if (order != null && !order.isEmpty() && order.indexOf(source) < 0) continue;
            rows.add(new String[]{file, source});
        } while (cursor.moveToNext());
        if (order != null && !order.isEmpty()) {
            // List.sort 是稳定排序（TimSort）：同级保持库内顺序。
            rows.sort((a, b) -> Integer.compare(order.indexOf(a[1]), order.indexOf(b[1])));
        }
        return rows;
    }

    /// 从候选行里按 [order] 选 source 优先级最高（rank 最小且 >=0）的一行。
    /// order 为空 → 返回首行（兼容无配置旧库）；全被过滤掉 → null。
    /// 返回 {file, source}。
    private static String[] pickByOrder(Cursor cursor, List<String> order) {
        if (cursor == null || !cursor.moveToFirst()) return null;
        if (order == null || order.isEmpty()) {
            return new String[]{cursor.getString(0), cursor.getString(1)};
        }
        String[] best = null;
        int bestRank = Integer.MAX_VALUE;
        do {
            String source = cursor.getString(1);
            int rank = order.indexOf(source);
            if (rank < 0) continue; // 禁用 / 未列入 → 跳过
            if (rank < bestRank) {
                bestRank = rank;
                best = new String[]{cursor.getString(0), source};
            }
        } while (cursor.moveToNext());
        return best;
    }

    /// 枚举一个本地音频库内全部子来源（SELECT DISTINCT source）。
    /// 用独立 read-only 连接，避开与播放查询共享 db 的锁竞争 / 并发关闭。
    private void handleListLocalAudioSources(MethodCall call, MethodChannel.Result result) {
        String path = call.argument("path");
        if (path == null || path.isEmpty()) {
            result.success(new ArrayList<String>());
            return;
        }
        ioExecutor.execute(() -> {
            List<String> sources = new ArrayList<>();
            SQLiteDatabase db = null;
            try {
                File f = new File(path);
                if (f.exists()) {
                    db = SQLiteDatabase.openDatabase(path, null,
                        SQLiteDatabase.OPEN_READONLY
                            | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
                    try (Cursor c = db.rawQuery(
                            "SELECT DISTINCT source FROM entries", null)) {
                        while (c != null && c.moveToNext()) {
                            String s = c.getString(0);
                            if (s != null) sources.add(s);
                        }
                    }
                }
            } catch (Exception e) {
                android.util.Log.w("fushi-audio",
                    "listLocalAudioSources failed: " + path, e);
            } finally {
                if (db != null && db.isOpen()) db.close();
            }
            final List<String> out = sources;
            new Handler(Looper.getMainLooper()).post(() -> result.success(out));
        });
    }

    private void handleExtractLocalAudio(MethodCall call, MethodChannel.Result result) {
        String fileArg = call.argument("file");
        String sourceArg = call.argument("source");
        Integer dbIndexArg = call.argument("dbIndex");
        if (localAudioDbs.isEmpty() || fileArg == null || sourceArg == null) {
            result.success(null);
            return;
        }
        final int dbIndex = (dbIndexArg != null) ? dbIndexArg : 0;
        final File cacheDir = context.getCacheDir();
        ioExecutor.execute(() -> {
            synchronized (dbLock) {
                if (dbIndex < 0 || dbIndex >= localAudioDbs.size()) {
                    new Handler(Looper.getMainLooper()).post(() -> result.success(null));
                    return;
                }
                SQLiteDatabase db = localAudioDbs.get(dbIndex);
                if (db == null || !db.isOpen()) {
                    new Handler(Looper.getMainLooper()).post(() -> result.success(null));
                    return;
                }
                // 输出文件名 = (file,source) 的稳定 hash + 扩展名，与 blob 字节一一对应。
                // 已存在即同一字节，跳过查库 + 读 blob + 写盘（TODO-744：去重复写盘延迟）。
                String ext = fileArg.endsWith(".opus") ? ".opus" : ".mp3";
                File tempFile = new File(
                    cacheDir,
                    "local_audio_" + localAudioCacheKey(fileArg, sourceArg) + ext);
                if (tempFile.exists()) {
                    new Handler(Looper.getMainLooper()).post(() ->
                        result.success(tempFile.getAbsolutePath()));
                    return;
                }
                try (Cursor audioCursor = db.rawQuery(
                        "SELECT data FROM android WHERE file = ? AND source = ? LIMIT 1",
                        new String[]{fileArg, sourceArg})) {
                    if (audioCursor != null && audioCursor.moveToFirst()) {
                        byte[] audioData = audioCursor.getBlob(0);
                        try (FileOutputStream fos = new FileOutputStream(tempFile)) {
                            fos.write(audioData);
                        }
                        new Handler(Looper.getMainLooper()).post(() ->
                            result.success(tempFile.getAbsolutePath()));
                    } else {
                        new Handler(Looper.getMainLooper()).post(() -> result.success(null));
                    }
                } catch (Exception e) {
                    android.util.Log.w("fushi-audio", "extractLocalAudio failed", e);
                    new Handler(Looper.getMainLooper()).post(() -> result.success(null));
                }
            }
        });
    }

    private static String localAudioCacheKey(String file, String source) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] bytes = digest.digest((source + "\n" + file)
                .getBytes(StandardCharsets.UTF_8));
            String hex = bytesToHex(bytes);
            return hex.substring(0, Math.min(16, hex.length()));
        } catch (Exception e) {
            return Integer.toHexString((source + "\n" + file).hashCode());
        }
    }

    private static String bytesToHex(byte[] bytes) {
        StringBuilder builder = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            builder.append(String.format("%02x", b & 0xff));
        }
        return builder.toString();
    }

    private void handleExtractEmbeddedCover(MethodCall call, MethodChannel.Result result) {
        String audioPath = call.argument("audioPath");
        String outputPath = call.argument("outputPath");
        if (audioPath == null || outputPath == null) {
            result.success(null);
            return;
        }
        ioExecutor.execute(() -> {
            try {
                MediaMetadataRetriever retriever = new MediaMetadataRetriever();
                try {
                    retriever.setDataSource(audioPath);
                    byte[] art = retriever.getEmbeddedPicture();
                    if (art == null || art.length == 0) {
                        new Handler(Looper.getMainLooper()).post(() -> result.success(null));
                        return;
                    }
                    File outFile = new File(outputPath);
                    try (FileOutputStream fos = new FileOutputStream(outFile)) {
                        fos.write(art);
                    }
                    new Handler(Looper.getMainLooper()).post(() -> result.success(outputPath));
                } finally {
                    retriever.release();
                }
            } catch (Exception e) {
                android.util.Log.w("fushi-audio", "extractEmbeddedCover failed", e);
                new Handler(Looper.getMainLooper()).post(() -> result.success(null));
            }
        });
    }

    private void closeAllAudioDbsLocked() {
        if (indexFuture != null) {
            try {
                indexFuture.get(10, TimeUnit.SECONDS);
            } catch (Exception ignored) {}
            indexFuture = null;
        }
        for (SQLiteDatabase db : localAudioDbs) {
            if (db != null && db.isOpen()) {
                db.close();
            }
        }
        localAudioDbs.clear();
        localAudioDbPaths.clear();
        localAudioDbOrders.clear();
    }
}
