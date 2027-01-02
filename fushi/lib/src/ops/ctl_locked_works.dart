import 'package:fushi_audio/fushi_audio_core.dart'
    show SrtBook, SrtBookRepository;
import 'package:fushi_cli/fushi_cli.dart'
    show OpTaskStatus, ProcessLocalId, ProcessLocalTable, kAiPendingKey;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';

/// 上锁作品在清单里显示的名字。
const String kCtlLockedWorkTitle = '已上锁的作品';

/// 有作品上锁时，批量任务的报错 / 进度原文换成这一句（[CtlLockedWorks.batchText]）。
const String kCtlLockedBatchText = '有上锁的作品，原文可能提到它，解锁后才给出';

/// 控制通道 / AI 的「不点名」回答里，上锁（未解锁）作品的那几行：后台任务、运行记录、
/// 正在播放。行照给——任务确实在跑、占着机器，藏掉就查不到也取消不了——但认不出是哪部
/// 作品（拍板 design-ctl-lock-tasks）。
///
/// 只留白名单里的状态字段（[_stateFields] 与各处自己的 `keep`），其余一律不给：以后新加的
/// 字段（路径、报错、文件名）默认就不会漏。标题换成 [kCtlLockedWorkTitle]，作品键换成一个
/// 代号（[handleOf]）：同一部作品在这次运行里代号不变，没有任务号的任务（漫画 OCR）拿它取消，
/// 播放 / 阅读的撤销拿它认「还是不是同一部」。
///
/// 按键点名一部作品的操作不走这里，上锁就是「没有」（`CtlLibraryLookup`）。
final class CtlLockedWorks {
  const CtlLockedWorks._(
    this.visibility, {
    Set<String> srtUids = const <String>{},
    Set<String> collectionNames = const <String>{},
  }) : _srtUids = srtUids,
       _collectionNames = collectionNames;

  /// 不藏任何作品（纯函数测试用）。
  static const CtlLockedWorks none = CtlLockedWorks._(
    MediaVisibility.nothingLocked,
  );

  /// 只按 [visibility] 认（不认上锁合集的名字与配对的字幕书）：是不是上锁作品由调用方说
  /// （[row] 的 `hidden`）时用。
  factory CtlLockedWorks.of(MediaVisibility visibility) =>
      CtlLockedWorks._(visibility);

  static Future<CtlLockedWorks> load(FushiDatabase db) async {
    final MediaVisibility v = await MediaVisibility.load(db);
    if (!v.hidesAnything) return CtlLockedWorks._(v);
    return CtlLockedWorks._(
      v,
      srtUids: <String>{
        for (final SrtBook s in await SrtBookRepository(db).listAll())
          if (v.hidesReading(bookKey: s.bookKey, srtUid: s.uid)) s.uid,
      },
      collectionNames: <String>{
        for (final MediaCollectionRow c in await db.getAllMediaCollections())
          if (v.hidesCollection(c.id)) c.name,
      },
    );
  }

  final MediaVisibility visibility;

  /// 自己没上锁、配对的正文书上锁的字幕书。
  final Set<String> _srtUids;

  /// 上锁合集的名字（整理记录只记名字）。
  final Set<String> _collectionNames;

  /// 状态字段：不管属于哪部作品都能给。
  static const Set<String> _stateFields = <String>{
    // 句柄与种类
    'id', 'taskId', 'jobId', 'runId', 'n', 'kind', 'feature', 'origin',
    // 状态与进度
    'status', 'state', 'stage', 'stageProgress', 'phase', 'lifecycle',
    'action', 'progress', 'done', 'total', 'current', 'running', 'queued',
    'pending', 'pagesDone', 'pagesTotal', 'receivedBytes', 'totalBytes',
    'audioFiles', 'attempts', 'priority', 'autoOcr', 'errorCode', 'undone',
    'confidence', 'matchPercent', 'cancellable', 'cancelRequested',
    'canPause', 'canResume',
    // 播放
    'active', 'ready', 'playing', 'positionMs', 'durationMs', 'speed',
    'volume',
    // 时间
    'startedAt', 'createdAt', 'updatedAt', 'finishedAt', 'completedAt',
    'deferredUntil',
  };
  static const Set<String> _titleFields = <String>{
    'title',
    'work',
    'collection',
  };
  static const Set<String> _keyFields = <String>{'key', 'bookKey', 'bookUid'};

  /// [json] 里有没有哪个字符串点出一部上锁作品：作品键（带不带 `book:` / `video_episode:`
  /// 之类的前缀都认）、标题、上锁合集的 id 或名字。
  bool names(Object? json) {
    if (!visibility.hidesAnything) return false;
    return switch (json) {
      final String s => _namesText(s),
      final Iterable<Object?> list => list.any(names),
      final Map<Object?, Object?> map => map.entries.any(
        (MapEntry<Object?, Object?> e) =>
            (!_stateFields.contains(e.key) || e.key == 'id') &&
            (e.key == 'collectionId' && e.value is int
                ? visibility.hidesCollection(e.value! as int)
                : names(e.value)),
      ),
      _ => false,
    };
  }

  /// 按作品键 / 合集键 / 配对字幕书 uid 判定 [key] 是否属于上锁作品；
  /// 绝不拿标题做猜测（#6293）。
  bool hidesOwnerKey(String key) {
    if (!visibility.hidesAnything) return false;
    String rest = key.trim();
    for (int depth = 0; depth < 3; depth++) {
      if (rest.isEmpty) return false;
      if (visibility.hidesWork(key: rest) || _srtUids.contains(rest)) {
        return true;
      }
      if (collectionIdOfTagEntryKey(rest) case final int id
          when visibility.hidesCollection(id)) {
        return true;
      }
      final int cut = rest.indexOf(_prefixEnd);
      if (cut < 0) return false;
      rest = rest.substring(cut + 1);
    }
    return false;
  }

  bool _namesText(String text) {
    if (visibility.hidesWork(title: text) || _collectionNames.contains(text)) {
      return true;
    }
    return hidesOwnerKey(text);
  }

  static final RegExp _prefixEnd = RegExp('[:\u0000]');

  /// 清单里的一行：属于上锁作品就遮，否则原样。
  ///
  /// [hidden]：行里看不出、调用方从别处认出来的（音频文件、整理记录里的成员、已记录归属的下载任务）；
  /// [matchContent]：为 false 时只按 [hidden] 判定，不拿行内标题/文本做启发式匹配（#6293）；
  /// [keep]：这种行自己的、说不出是哪部作品的字段，原样给。
  Map<String, Object?> row(
    Map<String, Object?> row, {
    bool hidden = false,
    bool matchContent = true,
    Set<String> keep = const <String>{},
  }) {
    if (!hidden && (!matchContent || !names(row))) return row;
    final Map<String, Object?> out = <String, Object?>{
      for (final MapEntry<String, Object?> e in row.entries)
        if (_keyFields.contains(e.key))
          e.key: switch (e.value) {
            final String key when key.isNotEmpty => handleOf(key),
            _ => null,
          }
        else if (_titleFields.contains(e.key))
          e.key: kCtlLockedWorkTitle
        else if (keep.contains(e.key))
          e.key: e.value
        else if (_stateFields.contains(e.key) &&
            e.value is! Map &&
            e.value is! Iterable)
          // 任务号自己就写着作品键的（剧集 / 互联有声书下载），换成代号（[idOf] 认回来）。
          e.key: switch (e.value) {
            final String text when _namesText(text) => _handleOf(text),
            final Object? value => value,
          },
      'locked': true,
    };
    if (!_titleFields.any(out.containsKey)) out['title'] = kCtlLockedWorkTitle;
    return out;
  }

  /// 路由自己拼的长任务读数：[task] 先过 [row]，一句话说明只从遮过的那份里取——报错文字里
  /// 常带书名和路径，拿任务对象直接拼就绕过了遮盖。`ctl_*_routes.dart` 里不直接构造带 `data`
  /// 的 [OpTaskStatus]（守卫在 ctl_locked_works_test.dart）。
  ///
  /// [describe]：不是「种类 状态：报错」的，自己说。
  OpTaskStatus taskStatus(
    Map<String, Object?> task, {
    required bool terminal,
    required bool succeeded,
    bool hidden = false,
    String Function(Map<String, Object?> shown)? describe,
  }) {
    final Map<String, Object?> shown = row(task, hidden: hidden);
    final String head =
        describe?.call(shown) ?? '${shown['kind']} ${shown['status']}';
    return OpTaskStatus(
      terminal: terminal,
      succeeded: succeeded,
      summary: switch (shown['error']) {
        final Object error => '$head: $error',
        null => head,
      },
      data: shown,
    );
  }

  /// 一批作品共用、行里说不出属于哪一部的文字（批次的报错、进度说明）。里面常带当时那部的
  /// 片名、文件名或路径，写法不固定、认不可靠，所以有作品上锁时一律不给原文。属于某一部的
  /// 那一行不用它，走 [row]。
  String? batchText(String? text) =>
      text == null || !visibility.hidesAnything ? text : kCtlLockedBatchText;

  /// [rows] 逐行 [row]；不是对象的原样留下。
  List<Object?> rows(Object? rows, {Set<String> keep = const <String>{}}) =>
      <Object?>[
        for (final Object? r in rows is Iterable ? rows : const <Object?>[])
          r is Map ? row(r.cast<String, Object?>(), keep: keep) : r,
      ];

  /// 结果里交给外部 AI 判断的那一页（[kAiPendingKey]）：问完之后才上锁的作品，只剩份号
  /// （照样能勾掉），题目与内容不给。
  Map<String, Object?> aiPending(Map<String, Object?> page) =>
      page[kAiPendingKey] is! List
      ? page
      : <String, Object?>{...page, kAiPendingKey: rows(page[kAiPendingKey])};

  // ── 代号 ───────────────────────────────────────────────────────────────

  static final ProcessLocalTable<_LockedHandle> _handles =
      ProcessLocalTable<_LockedHandle>('locked');

  /// 上锁作品 [key]（条目键或裸键）对外的代号。
  static String handleOf(String key) =>
      _handleOf(LibraryCtlKey.tryParse(key)?.id ?? key);

  static String _handleOf(String text) {
    for (final _LockedHandle h in _handles.values) {
      if (h.key == text) return h.id.value;
    }
    return _handles
        .add((ProcessLocalId handle) => _LockedHandle(handle, text))
        .id
        .value;
  }

  /// 代号 → 裸键；不是代号的返回 null。只给认任务用（取消、按任务过滤）：按键点名作品的操作
  /// 不认代号，拿它问不出作品内容。
  static String? keyOfHandle(String handle) => _handles[handle]?.key;

  /// 对外给出的任务号 → 真任务号（[row] 可能把写着作品键的换成了代号）。
  static String idOf(String id) => keyOfHandle(id) ?? id;

  /// 两处记下的作品键是不是同一部：锁上之前记的是键、之后记的是代号（撤销要认得出）。
  static bool sameWork(Object? a, Object? b) => _bareKey(a) == _bareKey(b);

  static String? _bareKey(Object? value) =>
      value is! String || value.isEmpty ? null : bareKeyOf(value);

  /// 键或代号 → 裸键。
  static String bareKeyOf(String value) =>
      keyOfHandle(value) ?? LibraryCtlKey.tryParse(value)?.id ?? value;
}

final class _LockedHandle {
  const _LockedHandle(this.id, this.key);

  final ProcessLocalId id;
  final String key;
}

/// 配音包 / 有声书包的导出导入任务：占着的书里有上锁（未解锁）的就遮。
Map<String, Object?> ctlPackageTaskJson(
  MangaAudioPackageTask task,
  CtlLockedWorks locked,
) => locked.row(task.toJson(), hidden: locked.names(task.claims));
