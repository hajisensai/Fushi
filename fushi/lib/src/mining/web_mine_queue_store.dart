import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show AnkiNoteHandle, SubtitleCueTiming, SubtitleTrackTexts;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';

/// `web_mine_queue`（schema v90）的读写：网页播放器观看时入队、重放时按书取待办、
/// 逐条标 done / failed。纯 DB 层，不碰播放器。
class WebMineQueueStore {
  const WebMineQueueStore(this.db);

  final FushiDatabase db;

  /// 失败行 `error` 列里「Anki 里已有这张卡」的固定标记（网页档重放与本地暂存写入都写它）。
  /// [requeueFailed]（「全部重试」）据此跳过这类行：重排只会再撞一次重复、再失败一次，
  /// 自动 / 批量重试会无限重跑同一张。用户删了 Anki 里那张卡之后可以单行 [requeueRow]。
  static const String duplicateError = 'duplicate';

  /// 入队一句。[subtitleTracks] 是制卡句时间窗内主 / 副字幕原文（`{primary-subtitle}` /
  /// `{secondary-subtitle}`，v187 列），与 [fields] 一样在点下那一刻冻结——重放 / 落卡时
  /// 字幕轨可能已经换了。必填（可为 null = 这次确实没有字幕流）：每个入队口都得表态，
  /// 不会因为漏传而在网页档上悄悄出空字段（拍板台 `design-di6Ket2Np7-web-queue`）。
  /// [speechSubtitle] = 句子来自语音识别字幕，同样在入队时定下。
  Future<int> enqueue({
    required String bookUid,
    required String videoKey,
    required String href,
    required int cueStartMs,
    required int cueEndMs,
    required String sentence,
    required Map<String, String> fields,
    required SubtitleTrackTexts? subtitleTracks,
    required bool speechSubtitle,
    String? cueSentence,
    DateTime? now,
  }) {
    return db
        .into(db.webMineQueue)
        .insert(
          WebMineQueueCompanion.insert(
            bookUid: bookUid,
            videoKey: videoKey,
            href: href,
            cueStartMs: cueStartMs,
            cueEndMs: cueEndMs,
            sentence: sentence,
            cueSentence: Value<String?>(cueSentence),
            primarySubtitle: Value<String?>(_nonEmpty(subtitleTracks?.primary)),
            secondarySubtitle: Value<String?>(
              _nonEmpty(subtitleTracks?.secondary),
            ),
            fieldsJson: jsonEncode(<String, Object>{
              ...fields,
              if (subtitleTracks != null && subtitleTracks.cues.isNotEmpty)
                kWebMineSubtitleCuesKey: subtitleTracks.toJson()['cues']!,
              if (speechSubtitle) kWebMineSpeechSubtitleKey: true,
            }),
            createdAt: (now ?? DateTime.now()).millisecondsSinceEpoch,
          ),
        );
  }

  /// 待办按入队顺序（id 升序）。
  Future<List<WebMineQueueRow>> pending(String bookUid) {
    return (db.select(db.webMineQueue)
          ..where(
            ($WebMineQueueTable t) =>
                t.bookUid.equals(bookUid) &
                t.status.equals(WebMineQueueStatus.pending),
          )
          ..orderBy(<OrderingTerm Function($WebMineQueueTable)>[
            ($WebMineQueueTable t) => OrderingTerm.asc(t.id),
          ]))
        .get();
  }

  /// 有**网页档**待办的书，按各自最早一条待办的入队顺序（后台空闲自动制卡逐本跑）。
  ///
  /// 只取 `bookUid` 一列，在库里分组：调度每 30 秒问一次，整行读会把每条待办的
  /// `fieldsJson`（整份 Anki 字段，含词典释义）一起搬进 UI isolate，再在 Dart 里丢掉。
  /// `href != ''` 排掉本地视频「看完再制卡」的暂存行（`VideoMineQueue.stage` 写空
  /// `href`）：它们共用这张表，但媒体早已备好、不靠重放，后台重放调度认领不了。
  /// 这条过滤只属于本查询——[pending] 是两边共用的，不能带上。
  Future<List<String>> pendingBookUids() async {
    final Expression<int> firstId = db.webMineQueue.id.min();
    final List<TypedResult> rows =
        await (db.selectOnly(db.webMineQueue)
              ..addColumns(<Expression<Object>>[db.webMineQueue.bookUid])
              ..where(
                db.webMineQueue.status.equals(WebMineQueueStatus.pending) &
                    db.webMineQueue.href.equals('').not(),
              )
              ..groupBy(<Expression<Object>>[db.webMineQueue.bookUid])
              ..orderBy(<OrderingTerm>[OrderingTerm.asc(firstId)]))
            .get();
    return <String>[
      for (final TypedResult row in rows) row.read(db.webMineQueue.bookUid)!,
    ];
  }

  /// [bookUid] 写入 / 重放失败的行，按入队顺序（列表展示与重试）。
  Future<List<WebMineQueueRow>> failed(String bookUid) {
    return (db.select(db.webMineQueue)
          ..where(
            ($WebMineQueueTable t) =>
                t.bookUid.equals(bookUid) &
                t.status.equals(WebMineQueueStatus.failed),
          )
          ..orderBy(<OrderingTerm Function($WebMineQueueTable)>[
            ($WebMineQueueTable t) => OrderingTerm.asc(t.id),
          ]))
        .get();
  }

  /// [bookUid] 的待办条数。`COUNT(*)`，不读行（每次入队、每轮结束都要问一次）。
  Future<int> pendingCount(String bookUid) =>
      _count(bookUid, const <String>[WebMineQueueStatus.pending]);

  /// [bookUid] 还留在队列里的条数（待办 + 失败），角标用。
  Future<int> openCount(String bookUid) => _count(bookUid, const <String>[
    WebMineQueueStatus.pending,
    WebMineQueueStatus.failed,
  ]);

  /// 全库还排着队的张数，口径与各播放器自己的角标一致：网页档数待办（失败的在重放列表里
  /// 重试，角标不数），本地「看完再制卡」（`href` 为空）待办 + 失败都数。只数视频还在库的：
  /// 视频删了，它的卡没有入口可以打开，提醒了也做不了。
  Future<int> queuedCount() async {
    final Expression<int> rows = countAll();
    final TypedResult result =
        await (db.selectOnly(db.webMineQueue).join(<Join>[
                innerJoin(
                  db.videoBooks,
                  db.videoBooks.bookUid.equalsExp(db.webMineQueue.bookUid),
                  useColumns: false,
                ),
              ])
              ..addColumns(<Expression<Object>>[rows])
              ..where(
                db.webMineQueue.status.equals(WebMineQueueStatus.pending) |
                    (db.webMineQueue.status.equals(WebMineQueueStatus.failed) &
                        db.webMineQueue.href.equals('')),
              ))
            .getSingle();
    return result.read(rows) ?? 0;
  }

  /// [queuedCount] 可能变了：队列表的任何改动，视频行的增删（改进度之类的更新不算）。
  /// 视频行走书库行读缓存（[VideoLibraryProjection]），不自己监听 `video_books`。
  Stream<void> queuedCountChanges() {
    late final StreamController<void> controller;
    final List<StreamSubscription<Object?>> subscriptions =
        <StreamSubscription<Object?>>[];
    controller = StreamController<void>(
      onListen: () {
        subscriptions
          ..add(
            db
                .tableUpdates(TableUpdateQuery.onTable(db.webMineQueue))
                .listen((_) => controller.add(null)),
          )
          ..add(
            VideoLibraryProjection.of(db)
                .changes(differs: videoBookMembershipDiffers)
                .listen((_) => controller.add(null)),
          );
      },
      onCancel: () async {
        for (final StreamSubscription<Object?> s in subscriptions) {
          await s.cancel();
        }
      },
    );
    return controller.stream;
  }

  Future<int> _count(String bookUid, List<String> statuses) async {
    final Expression<int> rows = countAll();
    final TypedResult result =
        await (db.selectOnly(db.webMineQueue)
              ..addColumns(<Expression<Object>>[rows])
              ..where(
                db.webMineQueue.bookUid.equals(bookUid) &
                    db.webMineQueue.status.isIn(statuses),
              ))
            .getSingle();
    return result.read(rows) ?? 0;
  }

  /// 一行写完了：直接出表。
  ///
  /// 完成行没有任何读取方（列表、角标、调度都只看 pending / failed），留着只会让
  /// 每条都带整份 `fieldsJson` 的表无限长大。
  ///
  /// 行不在了，[warning]（网页档重放时「没录到音频」「片段合成失败退回封面」之类，卡
  /// 照样建成但缺东西）就没有列可写，改记一条诊断日志，带上行 id 与 [noteId]：用户反馈
  /// 「卡没声音」时凭它对得上是哪张卡、当时缺了什么。[noteId] 本身不必留——卡已在 Anki 里。
  Future<void> markDone(int id, {AnkiNoteHandle? note, String? warning}) async {
    await remove(id);
    if (warning != null && warning.isNotEmpty) {
      ErrorLogService.instance.logDiagnostic(
        'web_mine_queue.markDone',
        'row $id mined with warnings: $warning (note: ${note ?? 'none'})',
      );
    }
  }

  /// 删掉旧版本留下的 `done` 行（那时完成只改状态、不删行），返回删了几行。只动
  /// `done`：pending / failed 是用户还没处理完的东西。
  Future<int> deleteDone() {
    return (db.delete(db.webMineQueue)..where(
          ($WebMineQueueTable t) => t.status.equals(WebMineQueueStatus.done),
        ))
        .go();
  }

  /// [deleteDone] 的「每个库只做一遍」版本，app 启动时由首页首帧调一次（`HomePage`）。
  /// 读方法（[pendingBookUids]、`VideoMineQueue.openCount`）不带这个删除副作用（#3722
  /// c15 遗留：以前挂在这两个读入口里，非 Windows 且不再打开本地视频播放页的用户旧
  /// done 行永远留着）。现在的代码不再产生 `done` 行，扫过一次之后表里就不会再有，
  /// 不必每次都扫全表。删失败（库正在关）不记「已扫」，下次启动再来。
  Future<void> sweepLegacyDone() async {
    if (_legacyDoneSwept[db] ?? false) return;
    await deleteDone();
    _legacyDoneSwept[db] = true;
  }

  static final Expando<bool> _legacyDoneSwept = Expando<bool>(
    'webMineQueueLegacyDoneSwept',
  );

  Future<void> markFailed(int id, String error) {
    return (db.update(
      db.webMineQueue,
    )..where(($WebMineQueueTable t) => t.id.equals(id))).write(
      WebMineQueueCompanion(
        status: const Value<String>(WebMineQueueStatus.failed),
        error: Value<String?>(error),
        minedAt: Value<int?>(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// 这一行这次**确定没送到**（后端不可达，见 `isUndeliveredMineFailure`）：仍是待办，
  /// 只把原因记下来给列表显示。下一次写入（含离开播放页时的自动写入）照常再试——
  /// 它不是失败，重发也不会造出重复卡。
  Future<void> markUndelivered(int id, String error) {
    return (db.update(
      db.webMineQueue,
    )..where(($WebMineQueueTable t) => t.id.equals(id))).write(
      WebMineQueueCompanion(
        status: const Value<String>(WebMineQueueStatus.pending),
        error: Value<String?>(error),
      ),
    );
  }

  /// [bookUid] 的失败行重新排队（用户点「全部重试」/「全部写入」），返回排回几行。
  ///
  /// 重复卡（`error` = [duplicateError]）不排：Anki 里已经有了，重排只会再失败一次。
  Future<int> requeueFailed(String bookUid) {
    return (db.update(db.webMineQueue)..where(
          ($WebMineQueueTable t) =>
              t.bookUid.equals(bookUid) &
              t.status.equals(WebMineQueueStatus.failed) &
              (t.error.isNull() | t.error.equals(duplicateError).not()),
        ))
        .write(
          const WebMineQueueCompanion(
            status: Value<String>(WebMineQueueStatus.pending),
            error: Value<String?>(null),
          ),
        );
  }

  /// 单行重试：失败行 [id] 排回待办（重复卡也可以——用户点的是这一行，多半已在 Anki 里删了
  /// 那张）。行不是失败态（已被别处写完 / 删掉 / 本来就在待办）时什么都不做，返回 false。
  Future<bool> requeueRow(int id) async {
    final int n =
        await (db.update(db.webMineQueue)..where(
              ($WebMineQueueTable t) =>
                  t.id.equals(id) & t.status.equals(WebMineQueueStatus.failed),
            ))
            .write(
              const WebMineQueueCompanion(
                status: Value<String>(WebMineQueueStatus.pending),
                error: Value<String?>(null),
              ),
            );
    return n > 0;
  }

  Future<int> remove(int id) => (db.delete(
    db.webMineQueue,
  )..where(($WebMineQueueTable t) => t.id.equals(id))).go();
}

String? _nonEmpty(String? value) =>
    value == null || value.isEmpty ? null : value;

/// 队列行上冻结的主 / 副字幕原文（[WebMineQueueStore.enqueue] 的逆）。两列都空 = null。
extension WebMineQueueRowSubtitleTracks on WebMineQueueRow {
  SubtitleTrackTexts? get subtitleTracks => SubtitleTrackTexts.ofStored(
    primary: primarySubtitle,
    secondary: secondarySubtitle,
    cues: SubtitleCueTiming.listFromJson(
      _decodeFieldsObject(fieldsJson)[kWebMineSubtitleCuesKey],
    ),
  );

  /// 入队时那条字幕是不是语音识别生成的；旧行没有这个键 = false。
  bool get speechSubtitle =>
      _decodeFieldsObject(fieldsJson)[kWebMineSpeechSubtitleKey] == true;
}

/// 入队时冻结的逐句字幕时间（[SubtitleTrackTexts.cues]）在行的 `fields_json` 里的键。它不是
/// 制卡字段，[decodeWebMineFields] 不返回它。
const String kWebMineSubtitleCuesKey = r'$subtitleCues';

/// 句子来自语音识别字幕的标记，与 [kWebMineSubtitleCuesKey] 同住 `fields_json`。
const String kWebMineSpeechSubtitleKey = r'$speechSubtitle';

Map<Object?, Object?> _decodeFieldsObject(String fieldsJson) {
  try {
    final Object? raw = jsonDecode(fieldsJson);
    if (raw is Map) return raw;
  } on FormatException {
    // 坏 JSON 当没有字段（调用方各自回空）。
  }
  return const <Object?, Object?>{};
}

/// 行里冻结的 Anki 字段映射。
Map<String, String> decodeWebMineFields(String fieldsJson) => <String, String>{
  for (final MapEntry<Object?, Object?> e in _decodeFieldsObject(
    fieldsJson,
  ).entries)
    if (e.key != kWebMineSubtitleCuesKey && e.key != kWebMineSpeechSubtitleKey)
      e.key.toString(): e.value?.toString() ?? '',
};
