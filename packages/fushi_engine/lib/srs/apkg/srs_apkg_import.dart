/// Anki .apkg / .colpkg 导入（PR3b，铁律 C）。
///
/// 新旧两种格式解出 SQLite 之后走同一条路径（见 srs_anki_package.dart）。导入事件的身份与内容只由来源决定：
/// 笔记类型 / 字段 / 模板 / 笔记 / 卡片的 ID 按 SrsIds 规则派生，revlog 日志与导入锚点按
/// anki_import_rules.dart 的规则写；多台设备各自导入同一个包，同步后不出重复。
///
/// 包里有 `fushi-ext`（Fushi 自己导出的包）时按它恢复 Fushi 日志与牌组设置，revlog 只作校验；
/// Anki 端在导出之后新增的 revlog 照常按来源规则导入。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart' show ListEquality;
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:fushi_engine/srs/apkg/anki_collection_snapshot.dart';
import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';
import 'package:fushi_engine/srs/apkg/srs_fushi_ext.dart';
import 'package:fushi_engine/srs/apkg/srs_import_options.dart';
import 'package:fushi_engine/srs/apkg/srs_media_loader.dart';
import 'package:fushi_engine/srs/apkg/srs_import_report.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_legacy_lapis_migration.dart'
    show SrsLegacyLapisMigrationOps, srsLapisDeckRenamed;

export 'package:fushi_engine/srs/apkg/srs_anki_package.dart'
    show SrsImportException, SrsZstdDecoder;
export 'package:fushi_engine/srs/apkg/srs_import_options.dart';
export 'package:fushi_engine/srs/apkg/srs_import_report.dart';

/// 导入被调用方叫停（`shouldStop` 在两批之间返回 true）。已落库的批保留：每批只含完整的
/// 笔记（一条笔记的事件不会跨批），且导入幂等，重新导入同一份来源会补齐剩下的。
class SrsImportStopped implements Exception {
  const SrsImportStopped();

  @override
  String toString() => 'SrsImportStopped';
}

/// 媒体落盘回调：返回存储后的文件名（例如按内容哈希改名），字段里的引用按它改写。
///
/// [sha1] 是 [bytes] 的 SHA-1（40 位小写十六进制），已在媒体 worker 里算好（BUG-5927）：落盘方
/// 直接拿它定内容寻址名（[SrsMediaStore.storeHashed]），不在调用方 isolate 上再算一遍。
typedef SrsImportMediaSink =
    Future<String> Function(String name, Uint8List bytes, String sha1);

/// 导入一个 .apkg / .colpkg（新旧格式都支持）。
///
/// - [options]：对齐 Anki 导入页的五个选项（合并笔记类型 / 更新笔记 / 更新笔记类型 /
///   包含排程 / 包含牌组预设），默认值与 Anki 相同，见 [SrsAnkiImportOptions]。
///   .colpkg（整库包）也走这条合并路径：Anki 会用它替换整个集合，Fushi 不替换、不删本机任何数据。
/// - [zstdDecompress]：新格式需要的 zstd 解码，缺省用排程内核（FfiFsrsEngine.zstdDecompress）。
Future<SrsImportReport> importAnkiPackage({
  required SrsDbStore store,
  required Uint8List bytes,
  required SrsImportMediaSink storeMedia,
  SrsAnkiImportOptions options = const SrsAnkiImportOptions(),
  void Function(double progress)? onProgress,
  SrsZstdDecoder? zstdDecompress,
  bool Function()? shouldStop,
}) async {
  // 内存里的包落一份临时文件，走与 [importAnkiPackageFile] 同一条流式路径（只有一条解包实现）。
  final Directory tmp = await createScratchTemp('fushi_apkg_in_');
  try {
    final File f = File('${tmp.path}${Platform.pathSeparator}package.apkg');
    await f.writeAsBytes(bytes, flush: true);
    return await importAnkiPackageFile(
      store: store,
      file: f,
      storeMedia: storeMedia,
      options: options,
      onProgress: onProgress,
      zstdDecompress: zstdDecompress,
      shouldStop: shouldStop,
    );
  } finally {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄偶尔晚释放：临时目录留给系统清理。
    }
  }
}

/// 同 [importAnkiPackage]，从文件读。**不把整个包读进内存**（BUG：Android 上 AnkiDroid 导出的
/// 带媒体 .colpkg 整包 `readAsBytes` 后又被 Isolate.run 复制一份、archive 再把每个解压过的媒体
/// 缓存在条目上，峰值 ≈ 2×包 + 全部媒体解压后大小 → Out of Memory）：
/// 后台 isolate 只读 zip 中央目录、把集合流式解压到临时目录（见 [SrsAnkiPackage.openFile]），
/// 媒体在导入时按引用逐个从文件里取。新格式的集合经 [zstdDecompressFile] 文件到文件解 zstd；
/// 缺省时给了 [zstdDecompress] 就用它（读进内存解），否则用排程内核的文件到文件解码。
Future<SrsImportReport> importAnkiPackageFile({
  required SrsDbStore store,
  required File file,
  required SrsImportMediaSink storeMedia,
  SrsAnkiImportOptions options = const SrsAnkiImportOptions(),
  void Function(double progress)? onProgress,
  SrsZstdDecoder? zstdDecompress,
  SrsZstdFileDecoder? zstdDecompressFile,
  bool Function()? shouldStop,
}) async {
  final SrsZstdDecoder zstd = zstdDecompress ?? _defaultZstd;
  final SrsZstdFileDecoder zstdFile =
      zstdDecompressFile ??
      (zstdDecompress == null ? _defaultZstdFile : _fileViaBytes(zstd));
  final Directory work = await createScratchTemp('fushi_apkg_');
  final String path = file.path;
  final String workPath = work.path;
  final SrsAnkiPackage pkg;
  try {
    // 解 zip 目录、流式解压集合、zstd 是纯 CPU / IO 活：放后台 isolate，不卡 UI 帧（BUG-3549）。
    pkg = await runIsolateWithRoots(
      () => SrsAnkiPackage.openFile(
        path,
        zstd: zstd,
        zstdFile: zstdFile,
        workDir: workPath,
        // fushi-ext 的日志只有含学习进度的导入才用（BUG-5925）。
        extLogs: options.withScheduling,
      ),
      debugName: 'srs-apkg-open',
    );
  } catch (_) {
    try {
      await work.delete(recursive: true);
    } on FileSystemException {
      // 临时目录留给系统清理。
    }
    rethrow;
  }
  // 关闭时连同工作目录一起删（打开失败也删）。
  final SrsAnkiCollection col = await SrsAnkiCollection.openExtracted(
    pkg.collectionFile!,
  );
  return _importOpened(
    store: store,
    pkg: pkg,
    col: col,
    storeMedia: storeMedia,
    options: options,
    onProgress: onProgress,
    shouldStop: shouldStop,
  );
}

/// 导入本机 Anki 用户数据目录里的集合（[snapshot] = 集合文件的只读快照 + 原位媒体目录，
/// 见 [snapshotAnkiCollection]）。与 [importAnkiPackage] 走同一条导入路径、同一套 ID 派生：
/// 先迁移一次、之后又导入同一份集合导出的 .colpkg 不会出重复。
///
/// 用户的 Anki 数据只读：集合读的是快照，媒体只按字段引用逐个读。
Future<SrsImportReport> importAnkiCollectionSnapshot({
  required SrsDbStore store,
  required AnkiCollectionSnapshot snapshot,
  required SrsImportMediaSink storeMedia,
  SrsAnkiImportOptions options = const SrsAnkiImportOptions(),
  void Function(double progress)? onProgress,
  bool Function()? shouldStop,
}) async {
  final AnkiMediaFolder media = AnkiMediaFolder(snapshot.mediaDir);
  final SrsAnkiPackage pkg = SrsAnkiPackage.fromCollectionFolder(
    mediaIndex: await media.index(),
    source: media.source,
  );
  final SrsAnkiCollection col = await SrsAnkiCollection.openFile(
    snapshot.collection,
  );
  return _importOpened(
    store: store,
    pkg: pkg,
    col: col,
    storeMedia: storeMedia,
    options: options,
    onProgress: onProgress,
    shouldStop: shouldStop,
  );
}

Future<SrsImportReport> _importOpened({
  required SrsDbStore store,
  required SrsAnkiPackage pkg,
  required SrsAnkiCollection col,
  required SrsImportMediaSink storeMedia,
  required SrsAnkiImportOptions options,
  required void Function(double progress)? onProgress,
  bool Function()? shouldStop,
}) async {
  // 媒体的读 / 解压 / 哈希在后台 worker 里做（BUG-5927），worker 随这次导入起停。
  final SrsMediaLoader media = SrsMediaLoader(pkg.mediaSource, pkg.zstd);
  try {
    final _Importer imp = _Importer(
      store: store,
      pkg: pkg,
      col: col,
      media: media,
      storeMedia: storeMedia,
      options: options,
      onProgress: onProgress,
      shouldStop: shouldStop,
    );
    // 导入之前自动打还原点（设计 §10.2）：导错了包能从时间线回到导入前。
    await store.sync2Checkpoint('apkg', 'import');
    return await store.bulkWrites(imp.run);
  } finally {
    // 按卡读 fushi-ext 日志的句柄与媒体 worker 的包文件句柄先关：Windows 上开着的文件删不掉工作目录。
    await media.close();
    await pkg.fushiExt?.logs?.close();
    await col.close();
  }
}

/// 缺省 zstd 解码（排程内核）。顶层函数：可随闭包送进后台 isolate。
Uint8List? _defaultZstd(Uint8List data) => FfiFsrsEngine.zstdDecompress(data);

/// 缺省 zstd 文件到文件解码（排程内核，一次 FFI 调用解完整个文件）。顶层函数：可随闭包送进
/// 后台 isolate。
bool _defaultZstdFile(String inPath, String outPath) =>
    FfiFsrsEngine.zstdDecompressFile(inPath, outPath) == SrsZstdFileResult.ok;

/// 只给了内存版解码（[SrsZstdDecoder]）时的文件版：读进内存解完再写回。调用方注入解码器
/// （测试、旧调用点）时语义不变；生产路径不注入，走 [_defaultZstdFile]。
SrsZstdFileDecoder _fileViaBytes(SrsZstdDecoder zstd) =>
    (String inPath, String outPath) {
      final Uint8List? out = zstd(File(inPath).readAsBytesSync());
      if (out == null) return false;
      File(outPath).writeAsBytesSync(out);
      return true;
    };

/// 一块来源笔记里本机已有那些的预读（[_Importer._prefetchExisting]）。只读快照：块里的写入一律
/// 攒成草稿，不会让它过时（恢复路径例外，它立即落库后自己刷新 [cards]）。
class _ExistingPrefetch {
  _ExistingPrefetch({
    required this.noteIdOfGuid,
    required this.notes,
    required this.cards,
    required this.cardEdits,
    required this.histories,
    required this.ankiLogsAt,
    required this.oldCardHeirs,
  });

  /// 这一块里没有本机已有的笔记：只带笔记 ID，其余预读为空。
  _ExistingPrefetch.onlyNoteIds(this.noteIdOfGuid)
    : notes = const <String, SrsNoteView?>{},
      cards = const <String, SrsCardCacheRow>{},
      cardEdits = const <String, SrsEntityEdits>{},
      histories = const <String, SrsCardHistory>{},
      ankiLogsAt = const <int, List<SrsAnkiLogAt>>{},
      oldCardHeirs = const <String, String>{};

  /// 这一块全部来源笔记的本机笔记 ID，按 guid（整块一次向内核要；逐条处理直接取，不再逐条跨 FFI）。
  final Map<String, String> noteIdOfGuid;

  final Map<String, SrsNoteView?> notes;
  final Map<String, SrsCardCacheRow> cards;
  final Map<String, SrsEntityEdits> cardEdits;
  final Map<String, SrsCardHistory> histories;

  /// 本机已有的 Anki 导入日志，按 revlog id（这一块已有笔记的来源 revlog；见 [SrsDbStore.ankiImportedLogsAt]）。
  final Map<int, List<SrsAnkiLogAt>> ankiLogsAt;

  /// [ankiLogsAt] 里不可见的卡此刻继承它历史的可见卡（见 [SrsDbStore.visibleHeirsOf]）；没有可见后继的不在里面。
  final Map<String, String> oldCardHeirs;
}

/// 一个来源笔记类型映射到本机的结果。
class _NtMap {
  _NtMap({
    required this.id,
    required this.name,
    required this.isCloze,
    required this.fieldIds,
    required this.templateIdByOrd,
    this.conflict,
    this.restored = false,
  });

  final String id;
  final String name;
  final bool isCloze;

  /// 按来源字段顺序（= notes.flds 的顺序）。
  final List<String> fieldIds;
  final Map<int, String> templateIdByOrd;

  /// 本机这个笔记类型先前被删、这次导入把它恢复了：它的笔记一律按「恢复」导回（见 [_Importer._importNote]）。
  final bool restored;

  /// 非 null = 不导入这个笔记类型的笔记（原因代码）。
  final String? conflict;
}

class _SrcCard {
  _SrcCard(Row r)
    : id = r['id'] as int,
      did = r['did'] as int,
      odid = r['odid'] as int,
      ord = r['ord'] as int,
      mod = (r['mod'] as int?) ?? 0,
      type = r['type'] as int,
      queue = r['queue'] as int,
      due = r['due'] as int,
      odue = r['odue'] as int,
      ivl = r['ivl'] as int,
      factor = r['factor'] as int,
      reps = r['reps'] as int,
      lapses = r['lapses'] as int,
      data = (r['data'] as String?) ?? '';

  final int id;
  final int did;
  final int odid;
  final int ord;

  /// Anki 卡片修改时刻（秒）。
  final int mod;
  final int type;
  final int queue;
  final int due;
  final int odue;
  final int ivl;
  final int factor;
  final int reps;
  final int lapses;
  final String data;

  /// 这张卡的 revlog（按 id 升序；只在带排程导入时读，见 [_Importer._importNotes]）。
  final List<_SrcRevlog> revlogs = <_SrcRevlog>[];

  /// 在筛选牌组里的卡按原牌组算。
  int get homeDeck => odid != 0 ? odid : did;
}

class _SrcRevlog {
  _SrcRevlog(Row r)
    : id = r['id'] as int,
      ease = r['ease'] as int,
      ivl = r['ivl'] as int,
      factor = r['factor'] as int,
      time = r['time'] as int,
      type = r['type'] as int;

  final int id;
  final int ease;
  final int ivl;
  final int factor;
  final int time;
  final int type;

  SrsAnkiRevlogRow get row => SrsAnkiRevlogRow(
    id: id,
    ease: ease,
    type: type,
    ivl: ivl,
    factor: factor,
  );

  /// 评分类：type 0/1/2 且 ease 1–4。
  bool get isRating => type <= 2 && type >= 0 && ease >= 1 && ease <= 4;

  bool get isFiltered => type == 3;
}

/// 能看一眼当前行的游标（归并用）：[row] 为 null 即已读完。
class _Peek {
  _Peek(this._cur) {
    next();
  }

  final IteratingCursor _cur;
  Row? row;

  void next() {
    row = _cur.moveNext() ? _cur.current : null;
  }
}

class _Importer {
  _Importer({
    required this.store,
    required this.pkg,
    required this.col,
    required this.media,
    required this.storeMedia,
    required this.options,
    required this.onProgress,
    this.shouldStop,
  }) : srcDay = SrsDayContext(
         utcOffsetMin: col.utcOffsetMin,
         rolloverHour: col.rolloverHour,
       );

  final SrsDbStore store;
  final SrsAnkiPackage pkg;
  final SrsAnkiCollection col;

  /// 媒体文件的读 / 解压 / 哈希（后台 worker，BUG-5927）。
  final SrsMediaLoader media;
  final SrsImportMediaSink storeMedia;
  final SrsAnkiImportOptions options;
  final void Function(double progress)? onProgress;

  /// 调用方叫停（后台导入任务被取消）：两批之间检查，见 [_stopIfAsked]。
  final bool Function()? shouldStop;

  /// 叫停了就把已攒的（都是完整的笔记）落库、补上前身链接，再抛 [SrsImportStopped]。
  Future<void> _stopIfAsked() async {
    if (!(shouldStop?.call() ?? false)) return;
    await _flush(force: true);
    if (_historyLinks.isNotEmpty) await store.writeEdits(_historyLinks);
    throw const SrsImportStopped();
  }

  /// 来源集合的「今天」口径（日志里的 utcOffset / 翻日也取它，保证多台设备导出同一份内容）。
  final SrsDayContext srcDay;
  late final int crtDay;
  final SrsImportReport report = SrsImportReport();

  final Map<int, _NtMap> _nts = <int, _NtMap>{};
  final Map<int, String> _deckOf = <int, String>{};
  final Map<String, String> _mediaRenames = <String, String>{};

  /// 包里下划线开头的媒体（共享样式文件除外、名字能当别名的）：原名 → 本机名。[run] 一开头就把它们全部存好，
  /// 映射笔记类型时已齐；带脚本的笔记类型（[_templatesRunScript]）据此记运行时媒体别名，首次用到时算一次。
  late final Map<String, String> _packageUnderscoreMedia = <String, String>{
    for (final MapEntry<String, String> e in _mediaRenames.entries)
      if (e.key.startsWith('_') &&
          !_isPackagedStyleFile(e.key) &&
          srsIsMediaAliasName(e.key) &&
          srsIsMediaAliasName(e.value))
        e.key: e.value,
  };

  /// 每个媒体条目只存一次：并发请求同一个名字共用同一个 future（预存与逐条导入可能
  /// 同时要它；以前「先记已处理、再 await 存」会让并发的第二个请求拿到还没算出的名字）。
  final Map<String, Future<String>> _mediaJobs = <String, Future<String>>{};

  /// 预存媒体的并发度（见 [_prefetchMedia]）。
  static const int _mediaConcurrency = 16;

  /// 进度条分段：扫描引用 0 → [_scanShare]，预存媒体 → [_mediaShare]，其余归笔记导入。
  ///
  /// 媒体段与笔记段按「工作量」分（BUG-5926；以前固定 5% / 45% / 50%，笔记重的包进度条两分钟冲到一半、
  /// 再爬十分钟，看着像卡死）：存一个媒体文件与落一条修改记录（一个非空字段 / 一张卡 / 一条日志）实测耗时相当
  /// （真实包 14.5 万媒体 104 s、约 78 万条修改记录 550 s，都约 0.7 ms 一项），所以各记一个单位，见 [_noteUnits]。
  /// 扫描只占约 1%。
  static const double _scanShare = 0.02;
  double _mediaShare = 0;

  /// 笔记段的总工作量（单位见 [_scanShare]）：扫描时数出，[_importNotes] 按 [_noteUnitsOf] 逐条累加到 [_noteUnitsDone]。
  int _noteUnits = 0;
  int _noteUnitsDone = 0;

  /// [_prefetchMedia] 扫出的「有字段带共享样式或媒体引用」的笔记（Anki 笔记 id）；null =
  /// 没扫过。不在其中的笔记逐条导入时字段原样用、不再扫一遍（含引用的字段只占约一成，
  /// 而字段全文上亿字符，重扫一遍要好几秒）。
  Set<int>? _notesWithRefs;

  /// 扫描时连续占用 UI isolate 的上限（毫秒），到了就让出一次事件循环。
  static const int _scanSliceMs = 8;

  /// 本批攒下的事件草稿：修改记录的序号在落库时（[SrsDbStore.importDrafts]）才分配。
  final List<SrsEventDraft> _pending = <SrsEventDraft>[];

  /// 已存在的卡要补写的新卡位置（重新导入 / 迁移补救，见 [_importNewPosition]），导入结束一次写。
  final Map<String, int> _positionRepairs = <String, int>{};

  // fushi-ext
  bool _extSameProfile = false;

  /// fushi-ext 的日志索引（含学习进度的导入才建，见 [SrsAnkiPackage.openFile]；按卡读，不常驻对象）。
  SrsFushiExtLogs? _extLogs;

  /// 同 profile 回导时补的「前身」链接（日志原样保留在前身卡上）。
  final List<SrsEditSpec> _historyLinks = <SrsEditSpec>[];

  /// 带 FSRS 参数、导入后改用 RWKV 的来源预设 id → 原算法（报告的「继续用 FSRS」用）。
  final Map<int, SrsAlgorithm> _fsrsOfPreset = <int, SrsAlgorithm>{};
  final Map<String, Map<String, Object?>> _extDecks =
      <String, Map<String, Object?>>{};
  final Map<String, Object?> _extNotes = <String, Object?>{};

  /// fushi-ext 记的笔记创建时刻（guid → 毫秒）。包里笔记的数字 id 是 [SrsIds.ankiNumericId]
  /// 派生的（与 AnkiConnect 同一套），不是创建时刻；没有这项时退回用数字 id（Anki 自己的包里
  /// 两者是一回事）。
  final Map<String, int> _extNoteCreatedAt = <String, int>{};

  String get profileUid => store.profileUid;

  /// Anki 的排程系统标签（gather.rs `remove_system_tags`）。
  static const Set<String> _schedulingTags = <String>{'marked', 'leech'};

  Future<SrsImportReport> run() async {
    try {
      return await _run();
    } finally {
      // 半路出错时可能还有批在落：等它们落完再收尾（调用方接着关来源库、结束整批写入），出的错让位给原来那个。
      for (final Future<void> f in _landing) {
        try {
          await f;
        } catch (_) {}
      }
    }
  }

  Future<SrsImportReport> _run() async {
    report.latestFormat = pkg.latestFormat;
    report.options = options;
    // Anki review 卡的 due 是「相对 crt 的天数」：crt（秒）在来源时区 / 翻日下的日历日。
    final DateTime crtDate = DateTime.fromMillisecondsSinceEpoch(
      col.crtSecs * 1000 +
          col.utcOffsetMin * 60000 -
          col.rolloverHour * 3600000,
      isUtc: true,
    );
    crtDay = srsDateToDay(crtDate.year, crtDate.month, crtDate.day);
    _readExt();
    for (final String name in pkg.mediaIndex.keys) {
      if (name.startsWith('_')) await _media(name);
    }
    for (final SrsAnkiNoteType nt in col.noteTypes.values) {
      _nts[nt.id] = await _mapNoteType(nt);
    }
    await _mapDecks();
    await _stopIfAsked();
    await _prefetchMedia();
    await _importNotes();
    if (options.withScheduling) await _importDeletedCardRevlogs();
    if (!options.withScheduling) {
      report.reviewLogsSkipped =
          col.db.select('SELECT count(*) AS n FROM revlog').first['n'] as int;
    }
    await _flush(force: true);
    if (_historyLinks.isNotEmpty) await store.writeEdits(_historyLinks);
    await _repairNewPositions();
    onProgress?.call(1);
    return report;
  }

  // ------------------------------------------------------------------ fushi-ext

  void _readExt() {
    final SrsFushiExt? ext = pkg.fushiExt;
    if (ext == null || !ext.usable) return;
    _extSameProfile = ext.profileUid == profileUid;
    _extLogs = ext.logs;
    _extDecks.addAll(ext.decks);
    _extNotes.addAll(ext.notes);
    _extNoteCreatedAt.addAll(ext.noteCreatedAt);
  }

  // ------------------------------------------------------------------ 媒体

  Future<String> _media(String name) => _mediaJobs[name] ??= _storeMedia(name);

  /// 导入笔记前把笔记字段引用的媒体并发存好，逐条导入时 [_media] 直接命中。
  ///
  /// 以前每条笔记逐个 await 自己的媒体，4 万个媒体文件一个接一个读、写；并发
  /// [_mediaConcurrency] 路后文件读写在 IO 线程池里重叠（实测从 Anki 迁移 1.5 万笔记 /
  /// 4 万媒体：媒体阶段约 140 秒 → 约 30 秒，连同媒体存储不再逐文件 fsync，见
  /// SrsMediaStore.store）。只是提前做、不改变存哪些：与 [_importNote] 同一批笔记（跳过
  /// 笔记类型缺失 / 冲突的）、同一批字段、同一个引用判据；字段里带共享样式引用的留给
  /// 逐条导入（样式展开后引用会变），漏掉的也照旧在逐条导入时补存。
  Future<void> _prefetchMedia() async {
    final List<String> names = <String>[];
    final Set<String> seen = <String>{};
    final Set<int> withRefs = <int>{};
    // 导入跑在 UI isolate：逐行读，连续算满 [_scanSliceMs] 就让出一次事件循环（字段全文
    // 上亿字符，一口气扫完要好几秒，期间界面不出帧）。
    final PreparedStatement notes = col.db.prepare(
      'SELECT id, mid, flds FROM notes',
    );
    final int total = max(
      1,
      col.db.select('SELECT count(*) AS n FROM notes').first['n'] as int,
    );
    final Stopwatch slice = Stopwatch()..start();
    int scanned = 0;
    try {
      final IteratingCursor cur = notes.selectCursor();
      while (cur.moveNext()) {
        scanned++;
        if (slice.elapsedMilliseconds >= _scanSliceMs) {
          onProgress?.call(_scanShare * scanned / total);
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
        final Row n = cur.current;
        final _NtMap? nt = _nts[n['mid'] as int];
        if (nt == null || nt.conflict != null) continue;
        final List<String> raw = (n['flds'] as String).split('\x1f');
        _noteUnits += _fieldUnits(nt, raw);
        for (int i = 0; i < nt.fieldIds.length && i < raw.length; i++) {
          final String html = raw[i];
          if (srsStyleRefsIn(html).isNotEmpty) {
            withRefs.add(n['id'] as int);
            continue;
          }
          final Set<String> refs = srsMediaRefsIn(html);
          if (refs.isEmpty) continue;
          withRefs.add(n['id'] as int);
          for (final String r in refs) {
            if (pkg.mediaIndex.containsKey(r) && seen.add(r)) names.add(r);
          }
        }
      }
    } finally {
      notes.close();
    }
    _notesWithRefs = withRefs;
    _noteUnits += _cardAndLogUnits();
    _mediaShare =
        _scanShare +
        (1 - _scanShare) * names.length / max(1, names.length + _noteUnits);
    if (names.isEmpty) return;
    int next = 0;
    int done = 0;
    // 一路叫停或出错后其余各路也停下：[Future.wait] 要等每一路都结束才报错，不停的话
    // 剩下的几路会把余下的媒体全部存完。
    bool halted = false;
    Future<void> worker() async {
      try {
        while (!halted && next < names.length) {
          await _media(names[next++]);
          done++;
          // 进度与叫停每 50 个文件一次（真实集合上约几十毫秒一次，叫停仍即时）；叫停时
          // 只存了媒体、还没写笔记，重导照常补齐。
          if (done % 50 == 0) {
            onProgress?.call(
              _scanShare + (_mediaShare - _scanShare) * done / names.length,
            );
            await _stopIfAsked();
          }
        }
      } catch (_) {
        halted = true;
        rethrow;
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < min(_mediaConcurrency, names.length); i++) worker(),
    ]);
  }

  Future<String> _storeMedia(String name) async {
    final String? entry = pkg.mediaIndex[name];
    final SrsLoadedMedia? loaded = entry == null
        ? null
        : await media.load(name, entry);
    if (loaded == null) {
      report.mediaMissing.add(name);
      return name;
    }
    final String stored = await storeMedia(name, loaded.bytes, loaded.sha1);
    report.mediaStored++;
    if (stored != name) _mediaRenames[name] = stored;
    return stored;
  }

  /// 笔记字段的 [_withMedia]：字段里既没有共享样式引用也没有媒体引用（绝大多数字段）时
  /// 同步原样返回，不进异步流程——迁移 1.5 万笔记要处理 45 万个字段，逐个 await 本身就是
  /// 秒级的开销。有引用时与 [_withMedia] 完全相同。
  FutureOr<String> _fieldWithMedia(String html) {
    if (srsStyleRefsIn(html).isEmpty && srsMediaRefsIn(html).isEmpty) {
      return html;
    }
    return _withMedia(html);
  }

  Future<String> _withMedia(String html, {bool includeStatic = false}) async {
    html = await _inlinePackagedStyles(html);
    final Set<String> refs = includeStatic
        ? _staticRefsIn(html)
        : srsMediaRefsIn(html);
    if (refs.isEmpty) return html;
    for (final String r in refs) {
      await _media(r);
    }
    return srsRewriteMediaRefs(html, _mediaRenames, anyStatic: includeStatic);
  }

  /// 模板 / CSS（已展开共享样式）引用的媒体：字段写法与下划线开头的静态文件（[srsMediaRefsIn]），再加引号 /
  /// 左括号后面、包里确有其文件的任意名字（`url(font.woff2)`、`<script src="x.js">`，[srsStaticMediaTokensIn]）。
  Set<String> _staticRefsIn(String html) => <String>{
    ...srsMediaRefsIn(html, includeStatic: true),
    ...srsStaticMediaTokensIn(html, pkg.mediaIndex.containsKey),
  };

  /// 来源笔记类型 [src] 的模板（正反面）与 CSS 静态引用的包内媒体原名（不存媒体，只扫）。
  Future<Set<String>> _noteTypeStaticRefs(SrsAnkiNoteType src) async =>
      <String>{
        for (final String text in <String>[
          for (final SrsAnkiTemplate t in src.templates) ...<String>[
            t.qfmt,
            t.afmt,
          ],
          src.css,
        ])
          ..._staticRefsIn(await _inlinePackagedStyles(text)),
      };

  /// 包里带着共享样式文件、字段里是它的引用行（没展开就导出的包）：按包内文件展开回内联
  /// `<style>`，落库时再统一去重成本机的共享样式文件。文件缺失或内容与文件名的哈希不符时原样保留。
  ///
  /// 包内文件先异步读齐（媒体读不卡 UI isolate），再用同步查表展开。
  Future<String> _inlinePackagedStyles(String html) async {
    final Set<String> names = srsStyleRefsIn(html);
    if (names.isEmpty) return html;
    final Map<String, String?> css = <String, String?>{};
    for (final String name in names) {
      final Uint8List? bytes = await pkg.mediaBytes(name);
      String? text;
      if (bytes != null) {
        try {
          final String decoded = utf8.decode(bytes);
          if (srsStyleMediaName(decoded) == name) text = decoded;
        } on FormatException {
          text = null;
        }
      }
      css[name] = text;
    }
    return srsExpandStyles(html, (String name) => css[name]);
  }

  // ------------------------------------------------------------------ 笔记类型

  /// 本机最后一次改某实体「内容」的时刻（导入选项「较新时」的比较基准）：
  /// [relevant] 选出的键里所有在场修改记录的 HLC 物理时刻取最大，没有就取 [fallback]。
  static int _lastEditMs(
    SrsEntityEdits edits,
    bool Function(String key) relevant,
    int fallback,
  ) {
    int out = fallback;
    for (final SrsRegister r in edits.registers) {
      if (!relevant(r.key)) continue;
      for (final SrsFieldEdit e in r.live) {
        if (e.hlc.physical > out) out = e.hlc.physical;
      }
    }
    return out;
  }

  /// 共享样式文件（`_fushi_style_<sha1>.css`）：引用行在导入时展开回内联样式（[_inlinePackagedStyles]），
  /// 不当运行时媒体。
  static bool _isPackagedStyleFile(String name) =>
      name.startsWith(kSrsStyleMediaPrefix) && name.endsWith('.css');

  /// 模板里有 `<script>` 或行内事件处理器（`onclick=` 之类）：卡面可能在运行时拼媒体名。
  static final RegExp _scriptInTemplate = RegExp(
    r'<script\b|<[a-z][^>]*\son[a-z]+\s*=',
    caseSensitive: false,
  );

  /// 来源笔记类型 [src] 的模板会不会跑脚本：会的话运行时媒体别名是包里全部下划线媒体（运行时拼出的名字静态
  /// 看不出来，只能全记），否则不记。
  static bool _templatesRunScript(SrsAnkiNoteType src) => src.templates.any(
    (SrsAnkiTemplate t) =>
        _scriptInTemplate.hasMatch(t.qfmt) ||
        _scriptInTemplate.hasMatch(t.afmt),
  );

  // 运行时媒体别名（[SrsFieldKeys.mediaAliases]）不算「内容」：它跟着模板正文的写入走（见 [_mapInto]），
  // 不参与「较新时更新」的比较。
  static bool _isNoteTypeContentKey(String key) =>
      key == SrsFieldKeys.name ||
      key == SrsFieldKeys.css ||
      key.startsWith('fieldDef/') ||
      key.startsWith('tmplDef/');

  static bool _isNoteContentKey(String key) =>
      key.startsWith('f/') || key == SrsFieldKeys.noteTags;

  /// 字段 / 模板 → 本机 ID（铁律 C）。
  static String _resolveId(
    int? configId,
    String name,
    Iterable<(String, int?)> have,
    String Function(int) byNum,
    String Function(String) byName,
  ) {
    final Map<String, int?> h = <String, int?>{
      for (final (String id, int? n) in have) id: n,
    };
    if (configId != null) {
      // ankiNum 已记成某项的别名 → 那一项。
      for (final MapEntry<String, int?> e in h.entries) {
        if (e.value == configId) return e.key;
      }
      final String direct = byNum(configId);
      if (h.containsKey(direct)) return direct;
      // 先前按名字回退生成、还没有 ankiNum 的项：只把 ankiNum 记成它的别名，ID 不换。
      final String named = byName(name);
      if (h.containsKey(named) && h[named] == null) return named;
      return direct;
    }
    return byName(name);
  }

  /// 本机已有的全部定义（含已删除的、内置默认值）。
  /// 本机笔记类型里有定义的全部字段 / 模板（未删除的物化结果 + 每条定义修改记录本身，含已删除的；
  /// 合并在字段寄存器内核里，见 [SrsNoteTypeView.definedFields]）。
  static (Map<String, SrsFieldDef>, Map<String, SrsTemplateDef>) _haveDefs(
    SrsNoteTypeView? view,
  ) => (
    <String, SrsFieldDef>{
      if (view != null)
        for (final SrsFieldDef f in view.definedFields) f.id: f,
    },
    <String, SrsTemplateDef>{
      if (view != null)
        for (final SrsTemplateDef t in view.definedTemplates) t.id: t,
    },
  );

  static List<String> _resolveFields(
    String ntId,
    SrsAnkiNoteType src,
    Map<String, SrsFieldDef> have,
  ) => <String>[
    for (final SrsAnkiField f in src.fields)
      _resolveId(
        f.configId,
        f.name,
        have.values.map((SrsFieldDef d) => (d.id, d.ankiNum)),
        (int n) => SrsIds.field(ntId, n),
        (String n) => SrsIds.fieldByName(ntId, n),
      ),
  ];

  static Map<int, String> _resolveTemplates(
    String ntId,
    SrsAnkiNoteType src,
    Map<String, SrsTemplateDef> have,
  ) => <int, String>{
    for (final SrsAnkiTemplate t in src.templates)
      t.ord: _resolveId(
        t.configId,
        t.name,
        have.values.map((SrsTemplateDef d) => (d.id, d.ankiNum)),
        (int n) => SrsIds.template(ntId, n),
        (String n) => SrsIds.templateByName(ntId, n),
      ),
  };

  /// 来源与本机笔记类型的字段 / 模板是不是同一组（Anki `equal_schema` 的对应：
  /// 来源的每一项都解析到本机一个未删除的项，且本机没有多出来的未删除项）。
  static bool _equalSchema(SrsNoteTypeView view, SrsAnkiNoteType src) {
    final (
      Map<String, SrsFieldDef> haveFields,
      Map<String, SrsTemplateDef> haveTmpls,
    ) = _haveDefs(
      view,
    );
    final Set<String> liveFields = <String>{
      for (final SrsFieldDef f in haveFields.values)
        if (!f.deleted) f.id,
    };
    final Set<String> liveTmpls = <String>{
      for (final SrsTemplateDef t in haveTmpls.values)
        if (!t.deleted) t.id,
    };
    final List<String> fields = _resolveFields(view.id, src, haveFields);
    final Iterable<String> tmpls = _resolveTemplates(
      view.id,
      src,
      haveTmpls,
    ).values;
    return fields.length == liveFields.length &&
        fields.toSet().length == fields.length &&
        liveFields.containsAll(fields) &&
        tmpls.length == liveTmpls.length &&
        tmpls.toSet().length == tmpls.length &&
        liveTmpls.containsAll(tmpls);
  }

  /// 「不合并笔记类型」时另建的那一份的 ankiNum：由来源身份 + 字段 / 模板组成确定性派生，
  /// 两台设备导入同一个包得到同一个 ID（铁律 C）；同一种结构再导入回到同一份副本
  /// （对应 Anki 的 get_previously_duplicated_notetype）。
  /// 规则在内核（gen4_ids/rules.rs `duplicate_note_type_anki_num`）。
  static int _duplicateAnkiNum(SrsAnkiNoteType src) =>
      SrsKernelIds.duplicateNoteTypeAnkiNum(
        sourceAnkiNum: src.ankiNum,
        cloze: src.isCloze,
        fields: <SrsDupPart>[
          for (final SrsAnkiField f in src.fields)
            (configId: f.configId, name: f.name),
        ],
        templates: <SrsDupPart>[
          for (final SrsAnkiTemplate t in src.templates)
            (configId: t.configId, name: t.name),
        ],
      );

  Future<_NtMap> _mapNoteType(SrsAnkiNoteType src) async {
    final String baseId = store.kernelIds.noteType(src.ankiNum);
    final String kind = src.isCloze
        ? SrsNoteTypeKind.cloze
        : SrsNoteTypeKind.standard;
    final SrsNoteTypeView? base = await store.noteType(baseId);
    if (base != null && base.kind != kind) {
      return _NtMap(
        id: baseId,
        name: src.name,
        isCloze: src.isCloze,
        fieldIds: const <String>[],
        templateIdByOrd: const <int, String>{},
        conflict: SrsImportIssueReason.noteTypeKindMismatch,
      );
    }
    // 本机删掉了的那一个不另建副本：导入就是把它恢复回来（结构按来源合进去，见 [_mapInto]）。
    if (base != null &&
        base.deletedAt == null &&
        !options.mergeNoteTypes &&
        !_equalSchema(base, src)) {
      // 不合并：本机那一个不动，来源笔记类型另建一份。
      final int dupNum = _duplicateAnkiNum(src);
      final String dupId = store.kernelIds.noteType(dupNum);
      final SrsNoteTypeView? dup = await store.noteType(dupId);
      if (dup == null) report.noteTypesDuplicated.add(src.name);
      return _mapInto(src, dupId, dupNum, dup);
    }
    return _mapInto(src, baseId, src.ankiNum, base);
  }

  Future<_NtMap> _mapInto(
    SrsAnkiNoteType src,
    String ntId,
    int ankiNum,
    SrsNoteTypeView? existing,
  ) async {
    final String kind = src.isCloze
        ? SrsNoteTypeKind.cloze
        : SrsNoteTypeKind.standard;
    final bool created = existing == null;
    // 先前导入过、后来在本机被删：重新导入即恢复（与笔记 / 牌组同一条规则）。以前只按「已存在」走，
    // 删除标记永远不清：笔记类型页里看不到，它的笔记全被当成「笔记类型已删」隐藏，浏览 / 复习都是 0。
    // 恢复时名字、CSS、模板一律回到来源：本机的旧定义只是删除前的残留，不参与「较新时更新」的比较。
    final bool restored = existing != null && existing.deletedAt != null;
    // 来源较新 / 总是 / 从不：只管名字、CSS、模板正文、已有项的名字与顺序。
    final bool update =
        existing == null ||
        restored ||
        options.updateNoteTypes.shouldUpdate(
          localMs: _lastEditMs(existing.edits, _isNoteTypeContentKey, 0),
          sourceMs: src.mtimeSecs * 1000,
        );
    final SrsNoteTypeView view;
    if (existing != null) {
      view = existing;
    } else {
      await store.importEvents(<SrsEvent>[
        SrsEntityEvent(
          SrsEntityRecord(
            id: ntId,
            profileUid: profileUid,
            kind: SrsEntityKind.noteType,
            payload: <String, Object?>{
              'ankiNum': ankiNum,
              'ntKind': kind,
              'createdAt': src.ankiNum,
            },
          ),
        ),
      ]);
      view = (await store.noteType(ntId))!;
    }

    final (
      Map<String, SrsFieldDef> haveFields,
      Map<String, SrsTemplateDef> haveTmpls,
    ) = _haveDefs(
      view,
    );
    final List<String> fieldIds = _resolveFields(ntId, src, haveFields);
    final Map<int, String> tmplByOrd = _resolveTemplates(ntId, src, haveTmpls);

    final Map<String, Object?> edits = <String, Object?>{};
    final Map<String, String> nameToId = <String, String>{};
    for (final (int i, SrsAnkiField f) in src.fields.indexed) {
      final String id = fieldIds[i];
      nameToId[f.name] = id;
      final SrsFieldDef? have = haveFields[id];
      final bool keepLocal = have != null && !update;
      final SrsFieldDef want = SrsFieldDef(
        id: id,
        name: keepLocal ? have.name : f.name,
        ord: keepLocal ? have.ord : f.ord,
        ankiNum: f.configId ?? have?.ankiNum,
      );
      if (have == null ||
          srsCanonicalJson(have.toValue()) !=
              srsCanonicalJson(want.toValue())) {
        edits[SrsFieldKeys.fieldDef(id)] = want.toValue();
      }
      // 字段说明：本地从没写过（没有这个键的记录）才取 Anki 里的；本地写过（含主动清空）
      // 一律保留，导入不覆盖也不复活。
      final String descKey = SrsFieldKeys.fieldDescription(id);
      if (f.description.isNotEmpty && view.edits[descKey] == null) {
        edits[descKey] = f.description;
      }
    }

    // 导入后这个笔记类型的模板正文与 CSS（写了的取来源的，没写的取本机的）：静态媒体别名只记它们引用着的。
    final List<String> finalTexts = <String>[];
    for (final SrsAnkiTemplate t in src.templates) {
      final String id = tmplByOrd[t.ord]!;
      final SrsTemplateDef? have = haveTmpls[id];
      final bool writeBody = have == null || update;
      final SrsTemplateDef want = SrsTemplateDef(
        id: id,
        name: writeBody ? t.name : have.name,
        ord: writeBody ? t.ord : have.ord,
        front: writeBody
            ? templateNamesToIds(
                await _withMedia(t.qfmt, includeStatic: true),
                nameToId,
              )
            : have.front,
        back: writeBody
            ? templateNamesToIds(
                await _withMedia(t.afmt, includeStatic: true),
                nameToId,
              )
            : have.back,
        ankiNum: t.configId ?? have?.ankiNum,
      );
      finalTexts
        ..add(want.front)
        ..add(want.back);
      if (have == null ||
          srsCanonicalJson(have.toValue()) !=
              srsCanonicalJson(want.toValue())) {
        edits[SrsFieldKeys.templateDef(id)] = want.toValue();
      }
    }

    // 来源删掉的项本地不删，只进报告。
    final Set<String> fieldSet = fieldIds.toSet();
    for (final SrsFieldDef f in haveFields.values) {
      if (!f.deleted && !fieldSet.contains(f.id)) {
        report.removedInSource.add(
          SrsImportRemovedItem(
            noteType: src.name,
            name: f.name,
            isTemplate: false,
          ),
        );
      }
    }
    final Set<String> tmplSet = tmplByOrd.values.toSet();
    for (final SrsTemplateDef t in haveTmpls.values) {
      if (!t.deleted && !tmplSet.contains(t.id)) {
        report.removedInSource.add(
          SrsImportRemovedItem(
            noteType: src.name,
            name: t.name,
            isTemplate: true,
          ),
        );
      }
    }

    // 排序字段（Anki `sortf`）：来源指定了第一个以外的字段、且本机从没设过（没有这个键的记录）时取来源的；本机设过
    // （含清回第一个字段）一律保留。第三方牌组常把编号之类放在第一个字段、把单词设成排序字段，浏览页靠它显示对。
    if (src.sortFieldOrd > 0 &&
        src.sortFieldOrd < fieldIds.length &&
        view.edits[SrsFieldKeys.sortField] == null) {
      edits[SrsFieldKeys.sortField] = fieldIds[src.sortFieldOrd];
    }

    String finalCss = view.css;
    if (update) {
      if (view.name != src.name) edits[SrsFieldKeys.name] = src.name;
      finalCss = await _withMedia(src.css, includeStatic: true);
      if (view.css != finalCss) edits[SrsFieldKeys.css] = finalCss;
    }
    finalTexts.add(finalCss);
    if (restored) {
      edits[SrsFieldKeys.deleted] = null;
      report.noteTypesRestored.add(src.name);
    }
    // 媒体别名（[SrsFieldKeys.mediaAliases]）：「原名 → 本机名」，两种来源——
    // - 静态（BUG-5958）：导入后的模板 / CSS 引用的是本机名（`<sha1>.<ext>`），原名只记在这里，导出时据此把文件
    //   和引用改回原名（Anki「检查媒体」只放过下划线开头的模板媒体）。只记导入后这个笔记类型的模板 / CSS 真的
    //   引用着的本机名：写正文时就是来源的全部静态引用，不写正文（本机较新 / 从不更新）时只记本机正文里仍在用的。
    // - 运行时（BUG-5950）：模板跑脚本时包里全部下划线媒体（运行时拼出的名字静态看不出来）。
    // 写正文时（新建 / 恢复 / 按选项更新）来源的覆盖本机同名的，本机多出来的旧别名保留（旧卡片 / 旧模板可能还在
    // 用）；不写正文时只补本机没有的。超上限时静态的先占位（它们确定被引用；运行时的只是猜测）。值没变（同一个
    // 包再导一次）不写。
    final bool countsAsUpdate = edits.isNotEmpty;
    final Map<String, String> staticAliases = await _staticAliases(
      src,
      finalTexts,
    );
    final Map<String, String> fromPackage = <String, String>{
      if (_templatesRunScript(src)) ..._packageUnderscoreMedia,
      ...staticAliases,
    };
    if (fromPackage.isNotEmpty) {
      final SrsMediaAliases haveAliases = view.mediaAliases;
      final Map<String, String> want = update
          ? <String, String>{...haveAliases.asMap, ...fromPackage}
          : <String, String>{...fromPackage, ...haveAliases.asMap};
      final SrsMediaAliases wantAliases = SrsMediaAliases.fromMap(
        want,
        first: staticAliases.keys.toSet(),
      );
      // 上限截掉的进报告。
      if (want.length > wantAliases.length) {
        report.mediaAliasesDropped[src.name] = want.length - wantAliases.length;
      }
      if (wantAliases != haveAliases) {
        edits[SrsFieldKeys.mediaAliases] = wantAliases.toWire();
      }
    }
    if (edits.isNotEmpty) {
      await store.editFields(SrsEntityKind.noteType, ntId, edits);
      if (countsAsUpdate && !created && !restored) report.noteTypesUpdated++;
    }
    return _NtMap(
      id: ntId,
      name: src.name,
      isCloze: src.isCloze,
      fieldIds: fieldIds,
      templateIdByOrd: tmplByOrd,
      restored: restored,
    );
  }

  /// 笔记类型 [src] 导入后的静态媒体别名（见 [_mapInto]）：来源模板 / CSS 静态引用、导入时改了名（[_mediaRenames]）
  /// 的原名 → 本机名，只留导入后这个笔记类型的模板 / CSS（[texts]）确实引用着的本机名。不为它另存媒体：只认已经
  /// 存过的（下划线媒体在 [run] 开头全部存好，写正文时其余的也已由 [_withMedia] 存好）。
  Future<Map<String, String>> _staticAliases(
    SrsAnkiNoteType src,
    List<String> texts,
  ) async {
    final Map<String, String> renamed = <String, String>{
      for (final String o in await _noteTypeStaticRefs(src))
        if (_mediaRenames[o] case final String stored
            when srsIsMediaAliasName(o) &&
                srsIsMediaAliasName(stored) &&
                !_isPackagedStyleFile(o))
          o: stored,
    };
    if (renamed.isEmpty) return renamed;
    final Set<String> stored = renamed.values.toSet();
    final Set<String> used = <String>{
      for (final String text in texts) ...<String>{
        ...srsMediaRefsIn(text, includeStatic: true).where(stored.contains),
        ...srsStaticMediaTokensIn(text, stored.contains),
      },
    };
    return <String, String>{
      for (final MapEntry<String, String> e in renamed.entries)
        if (used.contains(e.value)) e.key: e.value,
    };
  }

  // ------------------------------------------------------------------ 牌组

  Future<void> _mapDecks() async {
    final Set<int> used = <int>{
      for (final Row r in col.db.select(
        'SELECT DISTINCT CASE WHEN odid != 0 THEN odid ELSE did END AS d FROM cards',
      ))
        r['d'] as int,
    };
    final Map<String, SrsAnkiDeck> byName = <String, SrsAnkiDeck>{
      for (final SrsAnkiDeck d in col.decks.values)
        if (!d.filtered) d.name: d,
    };
    final Set<String> names = <String>{};
    for (final int id in used) {
      final SrsAnkiDeck? d = col.decks[id];
      if (d == null || d.filtered) continue;
      final List<String> parts = _parts(d.name);
      for (int i = 1; i <= parts.length; i++) {
        names.add(parts.sublist(0, i).join('::'));
      }
    }
    final List<String> ordered = names.toList()
      ..sort((String a, String b) {
        final int c = _parts(a).length.compareTo(_parts(b).length);
        return c != 0 ? c : a.compareTo(b);
      });

    SrsDeckTree tree = await store.deckTree();
    final Map<String, String> idByName = <String, String>{};
    final Set<String> created = <String>{};
    final Set<int> reportedPresets = <int>{};
    for (final String full in ordered) {
      final List<String> parts = _parts(full);
      final String leaf = parts.last;
      final String? parent = parts.length == 1
          ? null
          : idByName[parts.sublist(0, parts.length - 1).join('::')];
      String? found;
      for (final SrsDeckView d in tree.decks) {
        if (d.name == leaf && tree.parentOf(d.id) == parent) {
          found = d.id;
          break;
        }
      }
      found ??= _renamedLapisDeck(tree, full, parent);
      if (found != null) {
        idByName[full] = found;
        continue;
      }
      // 用户把先前导入的同名牌组改了名 / 挪了位置（全名派生的 ID 还活着、却不在这个全名上）：
      // 不复用，按 createDeck 的规则另挑 ID（[SrsDbStore.deckIdForNew]：备选 ID，或沿用名字与
      // 父牌组都一致的那个；以前这里重新派生出的还是同一个 ID，会把挪走的牌组改回来）。它不算
      // 本次「首次新建」，不带牌组设置（与以前相同）。
      final bool renamedImport =
          tree[srsImportedDeckId(profileUid, full)] != null;
      final String id = await store.deckIdForNew(leaf, parentId: parent);
      // 身份记录、名字 / 父牌组、牌组设置**同一个事务**落库（writeEdits）：以前先建牌组、全部
      // 建完再另起一轮写设置，中间失败或被杀时牌组已在、重跑不再算「新建」，设置永远不写（BUG-3552）。
      final Map<String, Object?> values = <String, Object?>{
        SrsFieldKeys.name: leaf,
        if (parent != null) SrsFieldKeys.deckParent: parent,
        // 先前导入过（或同名建过）、后来被删：重新导入即恢复。
        if (await _deckDeleted(id)) SrsFieldKeys.deleted: null,
        if (!renamedImport)
          ..._newDeckSettings(full, byName, created, reportedPresets),
      };
      // 新建的牌组明写每日上限单位（fushi-ext 带了就用它的，否则缺省的作答次数，与 [SrsDbStore.createDeck]
      // 同理）：没写过单位的只剩加这项设置之前的存量牌组，牌组页只提醒它们（[SrsDeckView.limitUnitSet]）。
      // 同样只在这个 ID 从没写过单位时补：恢复被删的旧牌组保留它原来明写的单位（如按卡片数）。
      if (!renamedImport &&
          (await store.entityEdits(
                SrsEntityKind.deck,
                id,
              ))[SrsFieldKeys.deckLimitUnit] ==
              null) {
        values.putIfAbsent(
          SrsFieldKeys.deckLimitUnit,
          () => SrsLimitUnit.reviews.wire,
        );
      }
      await store.writeEdits(
        <SrsEditSpec>[
          for (final MapEntry<String, Object?> v in values.entries)
            SrsEditSpec(SrsEntityKind.deck, id, v.key, v.value),
        ],
        records: <SrsEntityRecord>[
          SrsEntityRecord(
            id: id,
            profileUid: profileUid,
            kind: SrsEntityKind.deck,
            payload: const <String, Object?>{'createdAt': 0},
          ),
        ],
      );
      final SrsAlgorithm? fromFsrs = _fsrsOfPreset[byName[full]?.configId];
      if (fromFsrs != null && values.containsKey(SrsFieldKeys.deckAlgorithm)) {
        report.fsrsDecks[id] = fromFsrs;
      }
      idByName[full] = id;
      if (!renamedImport) created.add(full);
      tree = await store.deckTree();
    }

    for (final SrsAnkiDeck d in col.decks.values) {
      final String? id = idByName[d.name];
      if (id != null) _deckOf[d.id] = id;
    }

    // 不含牌组预设：新建的牌组用本机默认设置（Anki：预设 id 重置为默认预设）。
    if (!options.withDeckConfigs) {
      report.deckPresetsSkipped = <int>{
        for (final String full in ordered)
          if (created.contains(full) && byName[full] != null)
            byName[full]!.configId,
      }.where(col.presets.containsKey).length;
    }
  }

  /// Anki 牌组 [full]（本机父牌组 [parent]）先前导入过、又被 Lapis 迁移改名成了 Fushi Card
  /// （[SrsLegacyLapisMigrationOps.renameLapisDecks]）时，本机那个牌组的 ID；否则 null。
  ///
  /// 导入按「名字 + 父牌组」找牌组，Anki 那边仍叫「Lapis」，对不上改过名的本机牌组；以前这里就
  /// 另建一个「Lapis」并把卡挪进去，随后的改名又因同级已有「Fushi Card」被跳过——重跑迁移后
  /// 牌组重复、卡被拆成两半。认回的判据是确定的：按 Anki 全名派生的导入 ID（[srsImportedDeckId]）
  /// 还活着、仍在同一父牌组下、名字正是 [srsLapisDeckRenamed] 的结果——即它就是从这个 Anki 牌组
  /// 导入、再由迁移改名的那个。用户手改成别的名字的不认（照旧另建，见 [_mapDecks]）。
  String? _renamedLapisDeck(SrsDeckTree tree, String full, String? parent) {
    final String? renamed = srsLapisDeckRenamed(_parts(full).last);
    if (renamed == null) return null;
    final String id = srsImportedDeckId(profileUid, full);
    final SrsDeckView? d = tree[id];
    if (d == null || d.name != renamed || tree.parentOf(id) != parent) {
      return null;
    }
    return id;
  }

  /// 首次建牌组 [full] 时随它一起写的设置（预设参数 / 继承方式 / 收起 / fushi-ext 的牌组键）。
  /// [created] 是本次已新建的牌组全名（父牌组先于子牌组建）。牌组预设与 FSRS 参数各归一个开关
  /// （[SrsAnkiImportOptions.withDeckConfigs] / [SrsAnkiImportOptions.withFsrsParams]）；两个
  /// 都关时什么也不写（新牌组用本机默认，同 Anki）。
  Map<String, Object?> _newDeckSettings(
    String full,
    Map<String, SrsAnkiDeck> byName,
    Set<String> created,
    Set<int> reportedPresets,
  ) {
    final SrsAnkiDeck? src = byName[full];
    final Map<String, Object?> values = <String, Object?>{};
    final bool configs = options.withDeckConfigs;
    final bool fsrs = options.withFsrsParams;
    // 某个键归哪个开关：排程算法 / 参数 / 期望保留率归 FSRS 参数，其余（含继承方式）归预设；
    // 继承方式决定参数从哪个牌组取，两个开关任一开着都要写。
    bool wanted(String key) => key == SrsFieldKeys.deckParamsMode
        ? true
        : _fsrsDeckKeys.contains(key)
        ? fsrs
        : configs;
    if (configs || fsrs) {
      final SrsAnkiPreset? preset = src == null
          ? null
          : col.presets[src.configId];
      final List<String> parts = _parts(full);
      final String? parentName = parts.length == 1
          ? null
          : parts.sublist(0, parts.length - 1).join('::');
      final SrsAnkiDeck? parentSrc = parentName == null
          ? null
          : byName[parentName];
      // 父牌组也是本次新建、且两者的排程设置相同 → 继承；否则 own（顶层恒 own）。「相同」不只
      // 认同一个预设 id：Anki 里给子牌组复制一份内容一模一样的预设很常见，按 id 判会把这些子牌组
      // 全落成「单独设置」，之后改父牌组的参数就得逐个子牌组去改。
      final SrsAnkiPreset? parentPreset = parentSrc == null
          ? null
          : col.presets[parentSrc.configId];
      final bool inherit =
          preset != null &&
          parentPreset != null &&
          created.contains(parentName) &&
          _sameInheritedSettings(preset, parentPreset);
      if (preset != null) {
        values.addAll(
          _presetValues(
            preset,
            own: !inherit,
            report: reportedPresets.add(preset.id),
          ),
        );
      }
      if (parentName != null) {
        values[SrsFieldKeys.deckParamsMode] = inherit ? 'inherit' : 'own';
      }
      // Anki 里收起的牌组导入后同样收起（缺省展开，不写记录）。
      if (configs && src != null && src.collapsed) {
        values[SrsFieldKeys.deckCollapsed] = true;
      }
      final Map<String, Object?>? ext = _extDecks[full];
      if (ext != null) {
        for (final String k in srsFushiExtDeckKeys) {
          if (!ext.containsKey(k) || !wanted(k)) continue;
          if (srsFushiExtDeckValueValid(k, ext[k])) {
            values[k] = ext[k];
          } else {
            (report.invalidDeckSettings[full] ??= <String>[]).add(k);
          }
        }
      }
      values.removeWhere((String k, Object? _) => !wanted(k));
    }
    // 关着「使用 RWKV」：自己管参数的新牌组一律落在 FSRS 上——Fushi 自己导出的 RWKV 牌组改回
    // FSRS-7；没写算法的（两个开关都关、或不导入 FSRS 参数——算法键已在上面滤掉）也明确写
    // FSRS-7，否则会落到默认算法 RWKV。必须在上面的按开关过滤之后，不然又被滤掉。
    // 继承父牌组的子牌组不写，随父牌组。
    if (!options.useRwkv) {
      final Object? alg = values[SrsFieldKeys.deckAlgorithm];
      final bool owns =
          _parts(full).length == 1 ||
          values[SrsFieldKeys.deckParamsMode] == 'own';
      if (alg is Map && alg['alg'] == SrsAlgorithm.rwkv.wire) {
        values[SrsFieldKeys.deckAlgorithm] = <String, Object?>{
          ...alg.cast<String, Object?>(),
          'alg': SrsAlgorithm.fsrs7.wire,
        };
      } else if (alg == null && owns) {
        values[SrsFieldKeys.deckAlgorithm] = <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': true,
        };
      }
    }
    return values;
  }

  /// 两个预设落到 Fushi 后、随参数继承的那部分（记忆率、音频、算法、参数组、学习 / 重学步长）是否一致。
  /// 上限 / 最大间隔在 Fushi 里是每个牌组自己的，继承与否都照写，不参与比较；本次不导入的键
  /// （按 [SrsAnkiImportOptions.withDeckConfigs] / [SrsAnkiImportOptions.withFsrsParams]）也不比。
  bool _sameInheritedSettings(SrsAnkiPreset a, SrsAnkiPreset b) {
    if (a.id == b.id) return true;
    Map<String, Object?> inherited(SrsAnkiPreset p) =>
        _presetValues(p, own: true, report: false)
          ..remove(SrsFieldKeys.deckLimits)
          ..remove(SrsFieldKeys.deckMaxInterval)
          ..removeWhere(
            (String k, Object? _) => _fsrsDeckKeys.contains(k)
                ? !options.withFsrsParams
                : !options.withDeckConfigs,
          );
    return jsonEncode(inherited(a)) == jsonEncode(inherited(b));
  }

  /// 归「FSRS 参数」开关管的牌组键（其余预设键归「牌组预设」开关）。
  static const Set<String> _fsrsDeckKeys = <String>{
    SrsFieldKeys.deckAlgorithm,
    SrsFieldKeys.deckFsrs6Params,
    SrsFieldKeys.deckFsrs7Params,
    SrsFieldKeys.deckRetention,
    SrsFieldKeys.deckAutoOptimize,
  };

  /// 身份记录已存在、却不在牌组树里 = 先前导入过、后来被删。
  Future<bool> _deckDeleted(String id) async {
    final SrsColumns row = await store.readTable('entities', <String, Object?>{
      'ids': <String>[id],
      'bare': true,
    });
    if (row.rows == 0) return false;
    return (await store.deckTree())[id] == null;
  }

  static List<String> _parts(String full) => full
      .split('::')
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toList();

  Map<String, Object?> _presetValues(
    SrsAnkiPreset p, {
    required bool own,
    required bool report,
  }) {
    final Map<String, Object?> v = <String, Object?>{};
    List<double> steps(List<double> src, List<double> fallback, String kind) {
      final List<double> kept = srsSanitizeSteps(src, fallback);
      final List<double> removed = <double>[
        for (final double s in src)
          if (!(s > 0 && s < 1440)) s,
      ];
      if (removed.isNotEmpty && report && options.withDeckConfigs) {
        this.report.truncatedSteps.add(
          SrsImportTruncatedSteps(
            preset: p.name,
            kind: kind,
            removed: removed,
            kept: kept,
          ),
        );
      }
      return kept;
    }

    // 开着「使用 RWKV」时，没开 RWKV 的来源预设（FSRS / SM-2）的步长不带过来：那是给按到期日排程配的，
    // RWKV 牌组推荐不用步长（答错的卡由 RWKV 按回忆率决定何时再出）。不写步长 = RWKV 下不用步长、
    // 改回 FSRS 时用 FSRS 默认步长（[SrsDeckView.learnStepsFor]）。来源本来就是 RWKV 预设的照搬用户自己的
    // 设置；两种步长都是空的同样不写（与「不写」在 RWKV 下等价，且 Fushi 导出的 RWKV 牌组在预设里填的
    // 就是生效值空表，这样往返后仍是「没写过」）。
    // 步长随参数继承（拍板 design-subdeck-steps-inherit）：只写在 own 牌组上；继承上级的牌组与上级预设的
    // 步长相同（[_sameInheritedSettings] 把步长算进比较），不写也不丢。截断报告照样按预设记一次。
    final Map<String, Object?>? stepsValue =
        !options.useRwkv ||
            p.rwkvEnabled &&
                (p.learnSteps.isNotEmpty || p.relearnSteps.isNotEmpty)
        ? <String, Object?>{
            'learn': steps(
              p.learnSteps,
              SrsDeckView.defaultLearnSteps,
              'learn',
            ),
            'relearn': steps(
              p.relearnSteps,
              SrsDeckView.defaultRelearnSteps,
              'relearn',
            ),
          }
        : null;
    v[SrsFieldKeys.deckLimits] = <String, Object?>{
      'new': p.newPerDay,
      'review': p.reviewsPerDay,
    };
    if (p.maxIntervalDays > 0) {
      v[SrsFieldKeys.deckMaxInterval] = p.maxIntervalDays;
    }
    if (!own) return v;
    if (stepsValue != null) v[SrsFieldKeys.deckSteps] = stepsValue;
    // 音频两项随参数继承（只写在 own 牌组上）；与缺省值相同时不写，不产生多余记录。
    if (!p.autoplay) v[SrsFieldKeys.deckAutoplay] = false;
    if (!p.replayQuestion) v[SrsFieldKeys.deckReplayQuestion] = false;
    // 出卡顺序（srs_apkg_common.dart 的映射）同样随参数继承；映射后与缺省相同、或 Fushi 没有的顺序都不写。
    final SrsNewCardMix? mix = srsNewCardMixOfAnki(p.newMix);
    if (mix != null && mix != SrsNewCardMix.afterReviews) {
      v[SrsFieldKeys.deckNewMix] = mix.wire;
    }
    final SrsReviewCardOrder? order = srsReviewCardOrderOfAnki(p.reviewOrder);
    if (order != null && order != SrsReviewCardOrder.retrievability) {
      v[SrsFieldKeys.deckReviewOrder] = order.wire;
    }
    if (p.desiredRetention > 0 && p.desiredRetention < 1) {
      v[SrsFieldKeys.deckRetention] = p.desiredRetention;
    }
    // 带来的 FSRS 参数组（按它自己的算法存）。
    SrsAlgorithm? fsrs;
    List<double>? params;
    if (col.fsrsEnabled) {
      if (p.fsrs7Params.length == SrsAlgorithm.fsrs7.paramCount &&
          (p.fsrsVersion ?? 0) == 0) {
        fsrs = SrsAlgorithm.fsrs7;
        params = p.fsrs7Params;
      } else if (p.fsrs6Params.length == SrsAlgorithm.fsrs6.paramCount) {
        fsrs = SrsAlgorithm.fsrs6;
        params = p.fsrs6Params;
      }
    }
    // 开着「使用 RWKV」（默认）：一律用默认算法 RWKV（RWKV fork 的 rwkvReviewEnabled 预设本来就是）。
    // 带着 FSRS 参数来的预设参数照样存下、报告里写明，用户不要 RWKV 就在报告里「继续用 FSRS」或去
    // 牌组设置切回，参数还在；没有参数的（SM-2 或没优化过）同样写进报告，不静默换算法。
    // 关着：保留来源的 FSRS 算法，没有参数（含 Anki 里开了 RWKV 的）用 FSRS-7，同样进报告。
    // 「参数保留了、可以切回 FSRS」只在导入 FSRS 参数（[SrsAnkiImportOptions.withFsrsParams]）时
    // 成立：关着时算法 / 参数键在 [_newDeckSettings] 里整组滤掉，参数根本没落库，不能这样报。
    final bool rwkv = options.useRwkv;
    final bool keepsParams = options.withFsrsParams;
    if (report) {
      if (p.rwkvEnabled) {
        (rwkv ? this.report.rwkvPresets : this.report.rwkvPresetsOnFsrs).add(
          p.name,
        );
      } else if (fsrs == null) {
        (rwkv
                ? this.report.defaultAlgorithmPresets
                : this.report.defaultFsrsPresets)
            .add(p.name);
      } else if (rwkv && keepsParams) {
        this.report.fsrsPresets[p.name] = fsrs;
      }
    }
    if (rwkv && keepsParams && fsrs != null && !p.rwkvEnabled) {
      _fsrsOfPreset[p.id] = fsrs;
    }
    v[SrsFieldKeys.deckAlgorithm] = <String, Object?>{
      'alg': (rwkv ? srsDefaultAlgorithm : (fsrs ?? SrsAlgorithm.fsrs7)).wire,
      'auto': true,
    };
    if (fsrs != null && params != null) {
      final String? bad = _validate(fsrs, params);
      if (bad != null) {
        if (report && options.withFsrsParams) {
          this.report.invalidParams[p.name] = bad;
        }
      } else {
        v[fsrs == SrsAlgorithm.fsrs6
            ? SrsFieldKeys.deckFsrs6Params
            : SrsFieldKeys.deckFsrs7Params] = SrsParamSet(
          params: params,
        ).toValue();
      }
    }
    return v;
  }

  String? _validate(SrsAlgorithm alg, List<double> params) {
    if (params.length != alg.paramCount) {
      return 'expected ${alg.paramCount} params, got ${params.length}';
    }
    if (params.any((double x) => !x.isFinite)) return 'non-finite parameter';
    return store.engine.validateParams(alg, params);
  }

  // ------------------------------------------------------------------ 笔记 / 卡片 / 日志

  /// 一条笔记的非空字段数（每个落一条修改记录）。
  static int _fieldUnits(_NtMap nt, List<String> raw) {
    int n = 0;
    for (int i = 0; i < nt.fieldIds.length && i < raw.length; i++) {
      if (raw[i].isNotEmpty) n++;
    }
    return n;
  }

  /// 卡与（含学习进度时）日志的工作量总数：每张卡、每条 revlog、每条 fushi-ext 日志各一个单位。
  int _cardAndLogUnits() {
    int units =
        col.db.select('SELECT count(*) AS n FROM cards').first['n'] as int;
    if (options.withScheduling) {
      units +=
          col.db.select('SELECT count(*) AS n FROM revlog').first['n'] as int;
      units += _extLogs?.length ?? 0;
    }
    return units;
  }

  /// 一条已导入笔记的工作量（与 [_noteUnits] 同口径）。笔记类型缺失 / 冲突、没导入的笔记扫描时也没计。
  int _noteUnitsOf(Row n, List<_SrcCard> cards) {
    final _NtMap? nt = _nts[n['mid'] as int];
    if (nt == null || nt.conflict != null) return 0;
    int units = _fieldUnits(nt, (n['flds'] as String).split('\x1f'));
    for (final _SrcCard c in cards) {
      units++;
      if (options.withScheduling) {
        units += c.revlogs.length + (_extLogs?.countForCard(c.id) ?? 0);
      }
    }
    return units;
  }

  Future<void> _importNotes() async {
    // 笔记、卡、revlog 三条游标按同一个键序（笔记 id → 卡 ord → 卡 id → revlog id）各排一次、流式归并。
    // 以前每条笔记 `WHERE nid = ?`、每张卡 `WHERE cid = ?` 各查一次：来源库没有 ix_cards_nid /
    // ix_revlog_cid（第三方生成的包、测试夹具）时每次都是全表扫描，导入耗时随规模平方增长（5k 笔记
    // 25 s、15k 194 s、50k 约 38 min）。归并只依赖各表的主键，排序是一次 O(N log N)。
    final PreparedStatement notes = col.db.prepare(
      'SELECT id, guid, mid, mod, tags, flds FROM notes ORDER BY id',
    );
    final PreparedStatement cards = col.db.prepare(
      'SELECT nid, id, did, odid, ord, mod, type, queue, due, odue, ivl, '
      'factor, reps, lapses, data FROM cards ORDER BY nid, ord, id',
    );
    // 不导排程时用不到 revlog（[_importCardSchedule] 只在带排程时走）。JOIN cards 只收还有卡的 revlog；卡已删除的
    // 由 [_importDeletedCardRevlogs] 另走（BUG-4657）。
    final PreparedStatement? revlogs = options.withScheduling
        ? col.db.prepare(
            'SELECT c.nid AS nid, c.ord AS ord, r.cid AS cid, r.id AS id, '
            'r.ease AS ease, r.ivl AS ivl, r.factor AS factor, r.time AS time, '
            'r.type AS type FROM revlog r JOIN cards c ON c.id = r.cid '
            'ORDER BY c.nid, c.ord, c.id, r.id',
          )
        : null;
    // 本机已有哪些笔记：一次读出 ID 集合，新笔记不必逐条查库（绝大多数导入全是新笔记）。
    _existingNotes = await store.entityIds(SrsEntityKind.note);
    try {
      final IteratingCursor noteCur = notes.selectCursor();
      final _Peek cardCur = _Peek(cards.selectCursor());
      final _Peek? logCur = revlogs == null
          ? null
          : _Peek(revlogs.selectCursor());
      int done = 0;
      // 导入可能跑在 UI isolate：连续算满 [_scanSliceMs] 就让出一次事件循环（同 [_prefetchMedia]）。
      final Stopwatch slice = Stopwatch()..start();
      final List<(Row, List<_SrcCard>)> chunk = <(Row, List<_SrcCard>)>[];
      Future<void> drain() async {
        final _ExistingPrefetch pre = await _prefetchExisting(chunk);
        for (final (Row n, List<_SrcCard> cards) in chunk) {
          await _importNote(n, cards, pre);
          done++;
          _noteUnitsDone += _noteUnitsOf(n, cards);
          if (done % 50 == 0) {
            onProgress?.call(
              _mediaShare +
                  (1 - _mediaShare) *
                      min(1.0, _noteUnitsDone / max(1, _noteUnits)),
            );
          }
          if (slice.elapsedMilliseconds >= _scanSliceMs) {
            await Future<void>.delayed(Duration.zero);
            slice.reset();
          }
          await _flush();
          await _stopIfAsked();
        }
        chunk.clear();
      }

      while (noteCur.moveNext()) {
        final Row n = noteCur.current;
        final int nid = n['id'] as int;
        final List<_SrcCard> of = <_SrcCard>[];
        // 没有笔记的卡（nid 不在 notes 里）跳过，与以前按笔记查卡时一样不导。
        for (Row? r = cardCur.row; r != null; r = cardCur.row) {
          final int cn = r['nid'] as int;
          if (cn > nid) break;
          if (cn == nid) of.add(_SrcCard(r));
          cardCur.next();
        }
        if (logCur != null) {
          for (final _SrcCard c in of) {
            // 同序归并：先跳过排在这张卡之前的（属于被跳过的孤儿卡；没有笔记的卡的 revlog 由
            // [_importDeletedCardRevlogs] 另走），再收这张卡的。
            for (Row? r = logCur.row; r != null; r = logCur.row) {
              if (!_logBefore(r, nid, c.ord, c.id)) break;
              logCur.next();
            }
            for (Row? r = logCur.row; r != null; r = logCur.row) {
              if (r['cid'] as int != c.id) break;
              c.revlogs.add(_SrcRevlog(r));
              logCur.next();
            }
          }
        }
        chunk.add((n, of));
        if (chunk.length >= _noteChunk) await drain();
      }
      await drain();
    } finally {
      notes.close();
      cards.close();
      revlogs?.close();
    }
  }

  /// 来源包里卡已删除、revlog 还在的复习（BUG-4657）：cards 表里已没有这张卡（或卡所属的笔记已不在），上面的三路
  /// 归并按卡收 revlog，这些行一条不收。所有者定案：保留，只进统计与日历的历史，不参与排期。
  ///
  /// 承载：日志挂在 [SrsIds.deletedAnkiCard] 派生的卡 ID 上。这个 ID 不由任何笔记 × 模板派生，永远没有卡片缓存行：
  /// 缓存刷新只更新已有缓存行的卡（caches.rs `flush_cards`），复习队列 / 浏览 / 卡片历史都从卡片缓存出发，碰不到它；
  /// 有效复习投影（`refresh_stats`）对没有缓存行的卡也照常投影（归属自己），统计页与日历读的就是这张投影表。所以
  /// 不需要新表、新列或改内核。
  ///
  /// 同一来源卡的 revlog 按 id 升序走 [_revlogLog]（与活卡同一套 reps / lapses 推算，投影里的分类与成熟变化才对）；
  /// 不写导入锚点（没有卡可锚）。本 profile 里已经有同一次复习的不写，两种来路：
  /// - Anki 导入那份（之前导入时卡还在、或重复导入同一个包）：按 revlog id 查本机 Anki 日志，评分 / 复习类型 / 用时
  ///   都相同即是——没有笔记可比，判据同 [_importCardSchedule] 里认不出笔记的旧卡；
  /// - 原生那份（在 Fushi 复习 → 导出 apkg → Anki 删卡 → 不带 fushi-ext 导回来）：导出时 revlog id 取原生日志的发生
  ///   时刻，与原生日志之间没有血统链接，投影去重也只认 Anki 导入日志。按卡片历史内核的等价判据
  ///   （[srsImportEquivalentAny]：评分类、评分相同、时刻差 ≤ 1 秒）对本 profile 里时刻相近的原生日志判；没有卡可比，
  ///   另加用时相同（导出写的是 `min(用时, 60000)`），不把别的卡同一秒同评分的复习误判成它。
  /// fushi-ext 里记着的 revlog 本来就是 Fushi 导出的日志，同样不写。
  Future<void> _importDeletedCardRevlogs() async {
    final PreparedStatement q = col.db.prepare(
      'SELECT r.cid AS cid, r.id AS id, r.ease AS ease, r.ivl AS ivl, '
      'r.factor AS factor, r.time AS time, r.type AS type FROM revlog r '
      'WHERE NOT EXISTS (SELECT 1 FROM cards c JOIN notes n ON n.id = c.nid '
      'WHERE c.id = r.cid) ORDER BY r.cid, r.id',
    );
    final SrsFushiExtLogs? extRevlogs = _extLogs;
    final List<(int, List<_SrcRevlog>)> chunk = <(int, List<_SrcRevlog>)>[];
    int chunkLogs = 0;
    Future<void> drain() async {
      if (chunk.isEmpty) return;
      await _importDeletedCardChunk(chunk, extRevlogs);
      chunk.clear();
      chunkLogs = 0;
      await _flush();
      await _stopIfAsked();
    }

    try {
      final IteratingCursor cur = q.selectCursor();
      while (cur.moveNext()) {
        final Row r = cur.current;
        final int cid = r['cid'] as int;
        if (chunk.isEmpty || chunk.last.$1 != cid) {
          if (chunkLogs >= _batchEvents) await drain();
          chunk.add((cid, <_SrcRevlog>[]));
        }
        chunk.last.$2.add(_SrcRevlog(r));
        chunkLogs++;
      }
      await drain();
    } finally {
      q.close();
    }
  }

  /// [_importDeletedCardRevlogs] 的一块：每项 (来源卡 id, 它的 revlog 按 id 升序)。本机已有的同一次复习按块一次查。
  Future<void> _importDeletedCardChunk(
    List<(int, List<_SrcRevlog>)> chunk,
    SrsFushiExtLogs? extRevlogs,
  ) async {
    final Map<int, List<SrsAnkiLogAt>> present = <int, List<SrsAnkiLogAt>>{};
    for (final SrsAnkiLogAt l in await store.ankiImportedLogsAt(<int>[
      for (final (int _, List<_SrcRevlog> logs) in chunk)
        for (final _SrcRevlog r in logs) r.id,
    ])) {
      (present[l.revlogId] ??= <SrsAnkiLogAt>[]).add(l);
    }
    final List<SrsReviewLog> natives = await store.nativeRatingLogsNear(<int>[
      for (final (int _, List<_SrcRevlog> logs) in chunk)
        for (final _SrcRevlog r in logs) r.id,
    ]);
    bool alreadyPresent(_SrcRevlog r) {
      final int? rating = r.ease >= 1 && r.ease <= 4 ? r.ease : null;
      final String rtype = SrsReviewType.fromAnki(r.type);
      return (present[r.id] ?? const <SrsAnkiLogAt>[]).any(
        (SrsAnkiLogAt h) =>
            h.rating == rating &&
            h.reviewType == rtype &&
            h.durationMs == r.time,
      );
    }

    final (int nowMs, _) = store.now();
    // 过了 fushi-ext 与 Anki 那份判重的候选；与原生日志的等价整块一次 FFI 判。
    final List<SrsReviewLog> candidates = <SrsReviewLog>[];
    final List<List<SrsReviewLog>> nearby = <List<SrsReviewLog>>[];
    for (final (int cid, List<_SrcRevlog> revlogs) in chunk) {
      if (revlogs.last.id > nowMs + srsClockToleranceMs) {
        report.futureCards.add(cid);
        continue;
      }
      final String cardId = SrsIds.deletedAnkiCard(store.defaultDeckId, cid);
      final List<String> ids = SrsIds.importedRevlogs(cardId, <int>[
        for (final _SrcRevlog r in revlogs) r.id,
      ]);
      int reps = 0;
      int lapses = 0;
      int? lastRated;
      for (int i = 0; i < revlogs.length; i++) {
        final _SrcRevlog r = revlogs[i];
        if (r.isRating) {
          reps++;
          if (r.type == 1 && r.ease == 1) lapses++;
          lastRated = r.id;
        } else if (!r.isFiltered && r.row.isReset) {
          reps = 0;
          lapses = 0;
        }
        if (extRevlogs?.containsRevlogId(r.id) ?? false) {
          report.revlogsVerifiedByExt++;
          continue;
        }
        if (alreadyPresent(r)) {
          report.revlogsAlreadyPresent++;
          continue;
        }
        candidates.add(
          _revlogLog(
            cardId,
            r,
            id: ids[i],
            reps: reps,
            lapses: lapses,
            lastRated: lastRated,
            deletedAnkiCard: cid,
          ),
        );
        nearby.add(<SrsReviewLog>[
          for (final SrsReviewLog n in natives)
            if ((n.occurredAt - r.id).abs() <= srsImportEquivalenceWindowMs &&
                // 原生日志存真实用时，普通导出写 revlog 时封到 kSrsMaxAnswerDurationMs：按同一封顶比。
                min(n.durationMs, kSrsMaxAnswerDurationMs) == r.time)
              n,
        ]);
      }
    }
    final List<bool> equivalent =
        srsImportEquivalentAny(<(SrsReviewLog, List<SrsReviewLog>)>[
          for (int i = 0; i < candidates.length; i++)
            if (nearby[i].isNotEmpty) (candidates[i], nearby[i]),
        ]);
    int k = 0;
    for (int i = 0; i < candidates.length; i++) {
      if (nearby[i].isNotEmpty && equivalent[k++]) {
        report.revlogsAlreadyPresent++;
        continue;
      }
      if (pkg.fushiExt != null) report.revlogsNotInExt++;
      _pending.add(SrsReadyDraft(SrsLogEvent(candidates[i])));
      report.reviewLogsImported++;
      report.deletedCardRevlogsImported++;
    }
  }

  /// revlog 行（带所属卡的 nid / ord）是否排在卡 (nid, ord, cid) 之前（游标的键序）。
  static bool _logBefore(Row r, int nid, int ord, int cid) {
    final int n = r['nid'] as int;
    if (n != nid) return n < nid;
    final int o = r['ord'] as int;
    if (o != ord) return o < ord;
    return (r['cid'] as int) < cid;
  }

  /// 一批攒多少条事件再落库（一个事务 + 一次收尾与缓存刷新）。每批有固定开销（提交、收尾、WAL），太小就全花在这上面；
  /// 太大则单个事务占住连接太久（后台导入时用户仍在用复习页，别的写入要排在事务后面，至多等一批：[_land]）。带学习进度的
  /// 包约 400 条笔记一批，桌面上落一批 0.4 秒左右。
  static const int _batchEvents = 8000;

  /// 来源笔记按块处理：一块里本机已有的笔记，其笔记 / 卡片 / 修改记录 / 历史一次预读
  /// （[_prefetchExisting]）。不超过 [kSrsNoteViewsMax]：一块里本机已有笔记的视图一次读完。
  static const int _noteChunk = 200;

  /// 导入开始时本机已有的笔记 ID（见 [_importNotes]）。
  Set<String> _existingNotes = const <String>{};

  /// 来源卡片 → 本机卡片 ID（没有对应模板的卡跳过）。
  List<(_SrcCard, String)> _cardIdsOf(
    _NtMap nt,
    String noteId,
    List<_SrcCard> cards,
  ) => <(_SrcCard, String)>[
    for (final _SrcCard c in cards)
      if (_cardIdOf(nt, noteId, c) case final String id) (c, id),
  ];

  /// 一块来源笔记里本机已有的那些：笔记视图、卡片缓存行、卡片修改记录、（带排程时）卡片历史
  /// 各按块一次读出。以前每条已有笔记逐条读笔记、每张卡逐条读缓存行 / 修改记录 / 历史，
  /// 写入也逐条各开一个事务（重导入同一个包时每条笔记十几次往返）。
  Future<_ExistingPrefetch> _prefetchExisting(
    List<(Row, List<_SrcCard>)> chunk,
  ) async {
    final List<String> noteIds = <String>[];
    final List<String> cardIds = <String>[];
    final List<int> revlogIds = <int>[];
    // 整块的笔记 ID 一次向内核要。
    final List<String> guids = <String>[
      for (final (Row n, _) in chunk) n['guid'] as String,
    ];
    final List<String> chunkNoteIds = store.kernelIds.notes(guids);
    final Map<String, String> noteIdOfGuid = <String, String>{
      for (int i = 0; i < guids.length; i++) guids[i]: chunkNoteIds[i],
    };
    int at = -1;
    for (final (Row n, List<_SrcCard> cards) in chunk) {
      at++;
      final _NtMap? nt = _nts[n['mid'] as int];
      if (nt == null || nt.conflict != null) continue;
      final String noteId = chunkNoteIds[at];
      if (!_existingNotes.contains(noteId)) continue;
      noteIds.add(noteId);
      for (final (_SrcCard c, String cardId) in _cardIdsOf(nt, noteId, cards)) {
        cardIds.add(cardId);
        for (final _SrcRevlog r in c.revlogs) {
          revlogIds.add(r.id);
        }
      }
    }
    if (noteIds.isEmpty) return _ExistingPrefetch.onlyNoteIds(noteIdOfGuid);
    // 只有本机已有的笔记才可能已经有这条复习（新笔记的卡 ID 都是新的）：按 revlog id 一块一次查。
    final Map<int, List<SrsAnkiLogAt>> ankiLogsAt = <int, List<SrsAnkiLogAt>>{};
    if (options.withScheduling && revlogIds.isNotEmpty) {
      for (final SrsAnkiLogAt l in await store.ankiImportedLogsAt(revlogIds)) {
        (ankiLogsAt[l.revlogId] ??= <SrsAnkiLogAt>[]).add(l);
      }
    }
    final Set<String> hiddenHits = <String>{
      for (final List<SrsAnkiLogAt> ls in ankiLogsAt.values)
        for (final SrsAnkiLogAt l in ls)
          if (!l.visible) l.cardId,
    };
    // 一块来源笔记至多 [_noteChunk]（不到 [kSrsNoteViewsMax]）条，本机已有的视图也就至多一块：整块留到块写完。
    final Map<String, SrsNoteView?> notes = <String, SrsNoteView?>{};
    await store.forEachNoteViews(noteIds, notes.addAll);
    return _ExistingPrefetch(
      noteIdOfGuid: noteIdOfGuid,
      notes: notes,
      cards: <String, SrsCardCacheRow>{
        for (final SrsCardCacheRow r in await store.cardRows(cardIds)) r.id: r,
      },
      cardEdits: await store.entityEditsMany(SrsEntityKind.card, cardIds),
      histories: options.withScheduling
          ? await store.histories(cardIds)
          : const <String, SrsCardHistory>{},
      ankiLogsAt: ankiLogsAt,
      oldCardHeirs: await store.visibleHeirsOf(hiddenHits),
    );
  }

  /// 本批里当作新笔记攒下的：落库后按实际是否新建计入报告（BUG-3553），被实体归属闸拒掉的记冲突（BUG-5005）。
  final List<_PendingNewNote> _pendingNewNotes = <_PendingNewNote>[];

  /// 交去落库、还没落完的批（[_land]），按交出的顺序，至多 [_maxLanding] 批：读包、解析、拼草稿、编码在本 isolate，
  /// 落库在内核的后台 isolate，两边重叠着走（以前落库期间这边干等）。
  final List<Future<void>> _landing = <Future<void>>[];

  /// 一批在落、一批编好了等着。
  static const int _maxLanding = 2;

  /// 攒够一批就交去落库；[force]：有多少交多少，并等到全部落完。前面的批失败在这里抛出。
  Future<void> _flush({bool force = false}) async {
    if (_pending.length >= _batchEvents || (force && _pending.isNotEmpty)) {
      while (_landing.length >= _maxLanding) {
        await _landing.removeAt(0);
      }
      // 失败由 `await` 它的地方抛：在途时本 isolate 可能正在别处 await，不标的话会被当成没人接的异步错误。
      _landing.add(_land(after: _landing.lastOrNull)..ignore());
    }
    while (force && _landing.isNotEmpty) {
      await _landing.removeAt(0);
    }
  }

  /// 把攒下的草稿整批落库（[after] 那一批落完之后），按回包计入报告。
  Future<void> _land({Future<void>? after}) async {
    final List<SrsEventDraft> batch = List<SrsEventDraft>.of(_pending);
    final List<_PendingNewNote> newNotes = List<_PendingNewNote>.of(
      _pendingNewNotes,
    );
    _pending.clear();
    _pendingNewNotes.clear();
    final SrsImportDraftsResult landed = await store.importDrafts(
      batch,
      cardNotes: <String, String>{
        for (final _PendingNewNote p in newNotes)
          for (final String card in p.cardIds) card: p.noteId,
      },
      after: after,
    );
    for (final _PendingNewNote p in newNotes) {
      if (landed.foreignNotes.contains(p.noteId)) {
        // 同库另一份 profile 已有同 guid、另一个笔记类型的笔记（本包不合并笔记模板时落到了副本类型上）：内核的
        // 实体归属闸没让这条笔记落，它的日志、卡片修改也没落。记冲突，不算新增（BUG-5005 复核：以前照记「已添加」），
        // 它的卡片计数（[_CardTally]）整份不并进报告。
        report.conflictNotes.add(
          SrsImportNoteIssue(
            guid: p.guid,
            noteType: p.noteType,
            reason: SrsImportIssueReason.otherProfileNoteType,
          ),
        );
        continue;
      }
      p.tally.addTo(report);
      if (landed.existed.contains(p.noteId)) {
        // 攒批期间同一条笔记已被同步 / 别处建好：初值里键已有记录的没落（见
        // SrsEditDraft.initial），不算新增。
        report.notesSkipped++;
      } else {
        report.notesAdded++;
        report.cardsAdded += p.cards;
      }
    }
  }

  Future<void> _importNote(
    Row n,
    List<_SrcCard> cards,
    _ExistingPrefetch pre,
  ) async {
    final String guid = n['guid'] as String;
    final int mid = n['mid'] as int;
    final _NtMap? nt = _nts[mid];
    if (nt == null || nt.conflict != null) {
      report.conflictNotes.add(
        SrsImportNoteIssue(
          guid: guid,
          noteType: nt?.name ?? '$mid',
          reason: nt?.conflict ?? SrsImportIssueReason.missingNoteType,
        ),
      );
      return;
    }
    final List<String> raw = (n['flds'] as String).split('\x1f');
    final Map<String, String> fields = <String, String>{};
    final bool hasRefs = _notesWithRefs?.contains(n['id'] as int) ?? true;
    for (int i = 0; i < nt.fieldIds.length; i++) {
      if (i >= raw.length) {
        fields[nt.fieldIds[i]] = '';
        continue;
      }
      if (!hasRefs) {
        fields[nt.fieldIds[i]] = raw[i];
        continue;
      }
      final FutureOr<String> v = _fieldWithMedia(raw[i]);
      fields[nt.fieldIds[i]] = v is String ? v : await v;
    }
    final List<String> tags = (n['tags'] as String)
        .split(RegExp(r'\s+'))
        .where((String t) => t.isNotEmpty)
        // 不含排程：与 Anki 相同，去掉 marked / leech 这两个排程系统标签。
        .where(
          (String t) =>
              options.withScheduling ||
              !_schedulingTags.contains(t.toLowerCase()),
        )
        .toList();
    final String noteId = pre.noteIdOfGuid[guid]!;
    final SrsNoteView? existing = !_existingNotes.contains(noteId)
        ? null
        : pre.notes.containsKey(noteId)
        ? pre.notes[noteId]
        : await store.note(noteId);
    final String firstDeck = cards.isEmpty
        ? store.defaultDeckId
        : (_deckOf[cards.first.homeDeck] ?? store.defaultDeckId);

    final bool isNew = existing == null;
    final bool noteDeleted = existing != null && existing.deletedAt != null;
    // 先前导入过、后来在本机被删：重新导入即恢复（与牌组同一条规则，见 [_importDecks]；Anki
    // 里删掉的笔记不留身份，再导入就是新加）。以前按「已存在、较新时更新」走，本机内容的
    // 修改时刻晚于来源 mod → 记为未改动，删除标记永远不清：牌组复活了、笔记仍是删除态，
    // 卡片留在删牌组时移去的默认牌组里且被隐藏。
    //
    // 笔记类型这次被恢复的，它的笔记同样算恢复：删笔记类型时它们一并被删（[SrsNoteTypeStoreOps.deleteNoteType]），
    // 先前的导入只清了笔记的删除标记、笔记类型仍是删除态，笔记还在、却因笔记类型已删全部隐藏（再导入时
    // 「较新时更新」又算成已更新）——这些也要回到来源内容、卡片回到来源牌组。
    //
    // 本机已删的笔记连笔记类型也回到来源：Anki 里删掉的笔记不留身份，来源换过笔记类型（Anki「更改
    // 笔记类型」不换 guid）再导入就是按新类型新加。以前「本机笔记类型不同 → 冲突跳过」排在恢复
    // 之前，删了的笔记照样被拦，用户删光重导也永远导不回来（BUG-3890）。
    final bool restored = existing != null && (noteDeleted || nt.restored);
    final bool retype = noteDeleted && existing.noteTypeId != nt.id;
    final List<(_SrcCard, String)> cardIds = _cardIdsOf(nt, noteId, cards);
    bool update = false;
    _PendingNewNote? pendingNew;
    if (isNew) {
      // 新笔记的事件攒进本批，与它的卡片标志、日志同一个事务落库（以前每条笔记各自
      // 落两三次库、各刷新一遍缓存，见 BUG-3549）。
      _pending.addAll(
        store.newNoteDrafts(
          noteTypeId: nt.id,
          fieldsById: fields,
          deckId: firstDeck,
          tags: tags,
          source: SrsSourceRef.fromJson(_extNotes[guid]),
          guid: guid,
          noteId: noteId,
          createdAt: _extNoteCreatedAt[guid] ?? n['id'] as int,
        ),
      );
      pendingNew = _PendingNewNote(
        noteId,
        guid,
        nt.name,
        cards.length,
        <String>[for (final (_SrcCard _, String id) in cardIds) id],
      );
      _pendingNewNotes.add(pendingNew);
    } else if (existing.noteTypeId != nt.id && !retype) {
      report.conflictNotes.add(
        SrsImportNoteIssue(
          guid: guid,
          noteType: nt.name,
          reason: SrsImportIssueReason.noteTypeChanged,
        ),
      );
      // 本机换过笔记类型（旧 Lapis 迁到 Fushi 卡片）：内容与日志不动，但从没排过的新卡位置照样
      // 补上（写到继承这些卡的可见卡上，见 [_repairNewPositions]）——已迁移用户重迁的补救路径。
      if (options.withScheduling) {
        for (final _SrcCard c in cards) {
          final String? cardId = _cardIdOf(nt, noteId, c);
          if (cardId != null) _importNewPosition(cardId, c, noteExisted: true);
        }
      }
      return;
    } else if (restored) {
      // 删除标记、内容、标签、首选牌组一律回到来源：用户要的是「把它导回来」，本机的旧内容
      // 只是删除前的残留，不参与「较新时更新」的比较。
      update = true;
      // 恢复是少见路径，这里仍立即落库：恢复会改笔记的首选牌组 / 隐藏态，卡片缓存行（下面
      // 比较牌组用）要在它落库之后重读才是真值（没有自己牌组记录的卡跟着笔记走）。
      await store.editFields(SrsEntityKind.note, noteId, <String, Object?>{
        if (noteDeleted) SrsFieldKeys.deleted: null,
        if (retype) SrsFieldKeys.noteType: nt.id,
        for (final MapEntry<String, String> f in fields.entries)
          if (existing.field(f.key) != f.value)
            SrsFieldKeys.noteField(f.key): f.value,
        if (!const ListEquality<String>().equals(existing.tags, tags))
          SrsFieldKeys.noteTags: tags,
        if (existing.deckId != firstDeck) SrsFieldKeys.noteDeck: firstDeck,
      });
      for (final SrsCardCacheRow r in await store.cardRows(<String>[
        for (final (_SrcCard _, String id) in cardIds) id,
      ])) {
        pre.cards[r.id] = r;
      }
      report.notesRestored++;
    } else if (options.updateNotes.shouldUpdate(
      localMs: _lastEditMs(
        existing.edits,
        _isNoteContentKey,
        existing.createdAt,
      ),
      sourceMs: ((n['mod'] as int?) ?? 0) * 1000,
    )) {
      update = true;
      // 修改记录攒进本批（与新笔记同一个事务落库；以前每条已有笔记各开一个事务）。值没变且无
      // 冲突的键按块开头读到的现值滤掉（同 editFields 的规则）。
      final List<SrsEditDraft> drafts = store.newEditDrafts(
        SrsEntityKind.note,
        noteId,
        <String, Object?>{
          // 只写与本机物化值不同的项（缺记录的字段读作空、空标签不必再写一遍）。
          for (final MapEntry<String, String> f in fields.entries)
            if (existing.field(f.key) != f.value)
              SrsFieldKeys.noteField(f.key): f.value,
          if (!const ListEquality<String>().equals(existing.tags, tags))
            SrsFieldKeys.noteTags: tags,
        },
        current: existing.edits,
      );
      if (drafts.isNotEmpty) {
        _pending.addAll(drafts);
        report.notesUpdated++;
      } else {
        report.notesSkipped++;
      }
    } else {
      report.notesSkipped++;
    }

    // 这条笔记的卡片计数：已有笔记当场并进报告；新笔记随 [_PendingNewNote] 等落库回包，被实体归属闸拒掉的整份不计。
    final _CardTally tally = pendingNew?.tally ?? _CardTally();
    for (final (_SrcCard c, String cardId) in cardIds) {
      await _importCardFlags(
        cardId,
        c,
        firstDeck,
        pre,
        isNew: isNew,
        update: update,
        restored: restored,
      );
      if (options.withScheduling) {
        await _importCardSchedule(
          cardId,
          c,
          isNew ? null : pre.histories[cardId] ?? await store.history(cardId),
          noteId: noteId,
          ankiLogsAt: pre.ankiLogsAt,
          oldCardHeirs: pre.oldCardHeirs,
          tally: tally,
        );
      } else if (isNew && (c.type != 0 || c.queue < 0)) {
        tally.cardsResetToNew++;
      }
    }
    if (pendingNew == null) tally.addTo(report);
  }

  /// 来源卡在本机的卡 ID（模板按 ord 对应；填空题共用一个模板、按填空序号区分）。
  String? _cardIdOf(_NtMap nt, String noteId, _SrcCard c) {
    final String? tplId = nt.isCloze
        ? (nt.templateIdByOrd.isEmpty
              ? null
              : nt.templateIdByOrd[nt.templateIdByOrd.keys.reduce(min)])
        : nt.templateIdByOrd[c.ord];
    if (tplId == null) return null;
    return SrsIds.card(noteId, tplId, nt.isCloze ? c.ord + 1 : 0);
  }

  Future<void> _importCardFlags(
    String cardId,
    _SrcCard c,
    String noteDeck,
    _ExistingPrefetch pre, {
    required bool isNew,
    required bool update,
    bool restored = false,
  }) async {
    final String deck = _deckOf[c.homeDeck] ?? store.defaultDeckId;
    // 暂停属于排程（Anki 不含排程时整卡 schedule_as_new，暂停一并清掉）。
    final bool suspended = c.queue == -1;
    final bool withSuspend = options.withScheduling;
    if (isNew) {
      // 卡片随笔记在同一批里新建：修改记录直接攒进本批（本机没有这张卡的记录，不必读库判 no-op）。
      _pending.addAll(
        store.newEditDrafts(SrsEntityKind.card, cardId, <String, Object?>{
          if (deck != noteDeck) SrsFieldKeys.cardDeck: deck,
          if (withSuspend && suspended) SrsFieldKeys.suspended: true,
        }),
      );
      return;
    }
    // 缓存行与修改记录在块开头一次预读（[_prefetchExisting]）。
    final SrsCardCacheRow? row = pre.cards[cardId];
    if (row == null) return;
    // 本机已有的卡**不随重导换牌组**（同 Anki 导入：已存在的卡跳过，只更新笔记内容）。以前「较新时
    // 更新」也把卡挪进来源牌组，判据只看这张卡自己的牌组修改记录：用户改的是牌组名 / 父牌组（卡没有
    // 牌组记录）、或新版包换了牌组名时，来源牌组认不出、另建一个同源牌组，旧牌组里的同源卡被整批
    // 挪过去；用户把这个「重复」牌组连卡删掉，旧牌组的卡和笔记跟着全没了（BUG-5274）。
    // 唯一例外是恢复的笔记：本机那次挪动（删牌组「保留卡片」时移去默认牌组）正是要撤回的。
    final bool moveDeck = restored && row.deckId != deck;
    if (!restored && row.deckId != deck) report.cardsKeptInDeck++;
    final bool syncSuspend =
        update && withSuspend && row.suspended != suspended;
    if (!moveDeck && !syncSuspend) return;
    // 暂停：本机在来源卡片最后修改之后改过的（用户在 Fushi 里暂停 / 取消暂停过）不覆盖：按这个键的
    // 修改记录时刻与 Anki 卡片 mod 比，新的赢。以前笔记内容一更新就无条件改回 Anki 的暂停状态（BUG-3554）。
    final SrsEntityEdits edits =
        pre.cardEdits[cardId] ??
        await store.entityEdits(SrsEntityKind.card, cardId);
    final int sourceMs = c.mod * 1000;
    // 恢复的笔记不比（同上，回到来源状态）。
    bool localNewer(String key) =>
        !restored && _lastEditMs(edits, (String k) => k == key, 0) > sourceMs;
    // 同 moveCard / setSuspended，但攒进本批（以前每个键各开一个事务）。
    _pending.addAll(
      store.newEditDrafts(SrsEntityKind.card, cardId, <String, Object?>{
        if (moveDeck) SrsFieldKeys.cardDeck: deck,
        if (syncSuspend && !localNewer(SrsFieldKeys.suspended))
          SrsFieldKeys.suspended: suspended,
      }, current: edits),
    );
  }

  /// Anki 新卡的出卡位置（`due` 是新卡序号；在筛选牌组里时原值在 `odue`）→ Fushi 的
  /// [SrsFieldKeys.cardNewPosition]。以前不导：迁移后的新卡全部「没排过」，按笔记创建时刻出，
  /// Anki 里按词频 / 手动排好的顺序丢了。
  ///
  /// 本机已有的卡（重新导入 / 已迁移用户再迁一次）只补「从没排过」的：本机排过的（「按词频
  /// 重排新卡」、Fushi 里改过位置）不覆盖。
  void _importNewPosition(
    String cardId,
    _SrcCard c, {
    required bool noteExisted,
  }) {
    if (c.type != 0) return;
    final int pos = c.odid != 0 && c.odue != 0 ? c.odue : c.due;
    if (!noteExisted) {
      _pending.addAll(
        store.newEditDrafts(SrsEntityKind.card, cardId, <String, Object?>{
          SrsFieldKeys.cardNewPosition: pos,
        }),
      );
      return;
    }
    _positionRepairs[cardId] = pos;
  }

  /// 已有卡的新卡位置补救：导入的卡若已被换成别的卡（旧 Lapis 迁到 Fushi 卡片后旧卡隐藏），写到
  /// 继承它的可见卡上；只补此刻可见、还是新卡、从没排过位置的（本机排过的不覆盖）。
  Future<void> _repairNewPositions() async {
    if (_positionRepairs.isEmpty) return;
    final Map<String, String> owners = await store.historyOwnerIndex();
    final Map<String, int> target = <String, int>{};
    for (final MapEntry<String, int> e in _positionRepairs.entries) {
      target.putIfAbsent(owners[e.key] ?? e.key, () => e.value);
    }
    final Map<String, int> unpositioned = <String, int>{
      for (final SrsCardCacheRow c in await store.cardRows(target.keys))
        if (c.newPosition == null) c.id: target[c.id]!,
    };
    report.newPositionsRepaired = (await store.setNewCardPositions(
      unpositioned,
    )).length;
  }

  Future<void> _importCardSchedule(
    String cardId,
    _SrcCard c,
    // 已有笔记的卡在本机的历史（块开头预读）；新笔记为 null（据此也判断笔记是否已存在）。
    SrsCardHistory? existingHistory, {
    required String noteId,
    required Map<int, List<SrsAnkiLogAt>> ankiLogsAt,
    required Map<String, String> oldCardHeirs,
    required _CardTally tally,
  }) async {
    final List<_SrcRevlog> revlogs = c.revlogs;
    // 这条 revlog 已经在本 profile 里、只是落在另一张卡上（BUG-4254）：日志 ID 由本机卡 ID 派生，来源笔记换过
    // 模板 / 笔记类型（Lapis 迁到 Fushi 卡片、删光重导按来源类型恢复）后再导入，同一次复习会按新卡再写一份，
    // 统计 ×2。在这张卡的血统里（前身卡上）的：不写。不在血统里、那张卡已不可见（旧卡）且没有可见后继的：给这张卡
    // 接上 `historyFrom/<旧卡>`，历史随血统过来，不再写一份；那张卡仍可见、或旧卡的历史已由另一张可见卡继承
    // （[oldCardHeirs]）的：这次复习已经记在一张活卡上，同样不写也不接链（不让两张活卡共享一份历史）。别的笔记的卡不算；认不出笔记的旧卡（缓存行已没有）按评分 / 复习类型 / 用时都
    // 相同才认（不同集合恰好同一毫秒同评分同用时的复习不误认）。
    final Set<String> lineage = <String>{
      cardId,
      for (final SrsReviewLog l
          in existingHistory?.all ?? const <SrsReviewLog>[])
        l.cardId,
    };
    final Set<String> linkedOld = <String>{};
    bool presentElsewhere(_SrcRevlog r) {
      final List<SrsAnkiLogAt>? hits = ankiLogsAt[r.id];
      if (hits == null) return false;
      final int? rating = r.ease >= 1 && r.ease <= 4 ? r.ease : null;
      final String rtype = SrsReviewType.fromAnki(r.type);
      bool found = false;
      for (final SrsAnkiLogAt h in hits) {
        if (h.cardId == cardId) continue;
        if (h.rating != rating || h.reviewType != rtype) continue;
        if (h.noteId == null ? h.durationMs != r.time : h.noteId != noteId) {
          continue;
        }
        found = true;
        if (!lineage.contains(h.cardId) &&
            !h.visible &&
            !oldCardHeirs.containsKey(h.cardId)) {
          linkedOld.add(h.cardId);
        }
      }
      return found;
    }

    // 整张卡的 revlog id 一次批量派生（UUIDv5 在 native/fushi_compute 里算）。
    final List<String> revlogIds = SrsIds.importedRevlogs(cardId, <int>[
      for (final _SrcRevlog r in revlogs) r.id,
    ]);
    _importNewPosition(cardId, c, noteExisted: existingHistory != null);
    final (int nowMs, _) = store.now();
    // fushi-ext 的日志与 revlog 同口径判未来：它的发生时刻决定回导后的排序键（新代内核 `derived_log_hlc`），伪造的
    // fushi-ext 不能靠只改 ext、不改 revlog 绕过这道守卫。
    final List<SrsFushiExtLog> extLogs =
        await _extLogs?.forCard(c.id) ?? const <SrsFushiExtLog>[];
    int latest = revlogs.isEmpty ? 0 : revlogs.last.id;
    for (final SrsFushiExtLog e in extLogs) {
      if (e.log.occurredAt > latest) latest = e.log.occurredAt;
    }
    if (latest > nowMs + srsClockToleranceMs) {
      tally.futureCards.add(c.id);
      return;
    }

    // fushi-ext：恢复 Fushi 日志；它导出的 revlog 只作校验。
    final Set<int> extRevlogs = <int>{};
    if (extLogs.isNotEmpty) {
      for (final SrsFushiExtLog e in extLogs) {
        final int? rid = e.revlogId;
        if (rid != null) extRevlogs.add(rid);
        _pending.add(SrsReadyDraft(SrsLogEvent(_remapExtLog(e, cardId))));
        tally.fushiLogsRestored++;
      }
    }

    final List<SrsReviewLog>? native = existingHistory?.all
        .where((SrsReviewLog l) => l.origin == SrsLogOrigin.fushi)
        .toList();

    int reps = 0;
    int lapses = 0;
    int? lastRated;
    for (int i = 0; i < revlogs.length; i++) {
      final _SrcRevlog r = revlogs[i];
      final bool rating = r.isRating;
      if (rating) {
        reps++;
        if (r.type == 1 && r.ease == 1) lapses++;
        lastRated = r.id;
      } else if (!r.isFiltered && r.row.isReset) {
        reps = 0;
        lapses = 0;
      }
      if (extRevlogs.contains(r.id)) {
        tally.revlogsVerifiedByExt++;
        continue;
      }
      if (presentElsewhere(r)) {
        tally.revlogsAlreadyPresent++;
        continue;
      }
      if (pkg.fushiExt != null) tally.revlogsNotInExt++;
      _pending.add(
        SrsReadyDraft(
          SrsLogEvent(
            _revlogLog(
              cardId,
              r,
              id: revlogIds[i],
              reps: reps,
              lapses: lapses,
              lastRated: lastRated,
            ),
          ),
        ),
      );
      tally.reviewLogsImported++;
    }

    for (final String old in linkedOld) {
      _historyLinks.add(
        SrsEditSpec(
          SrsEntityKind.card,
          cardId,
          SrsFieldKeys.cardHistoryFrom(old),
          true,
        ),
      );
    }

    final SrsAnchorDecision d = srsDecideAnchor(
      sourceIsNew: c.type == 0,
      revlogs: <SrsAnkiRevlogRow>[for (final _SrcRevlog r in revlogs) r.row],
      collectionCreatedMs: col.crtSecs * 1000,
      equivalentToNative: (SrsAnkiRevlogRow last) {
        if (extRevlogs.contains(last.id)) return true;
        final List<SrsReviewLog>? nat = native;
        if (nat == null || nat.isEmpty) return false;
        final int at = revlogs.lastIndexWhere(
          (_SrcRevlog r) => r.id == last.id,
        );
        if (at < 0) throw StateError('No element');
        final SrsReviewLog imported = _revlogLog(
          cardId,
          revlogs[at],
          id: revlogIds[at],
          reps: 0,
          lapses: 0,
          lastRated: null,
        );
        // native 是这张卡的整份历史（含前身卡的日志），同一张逻辑卡。判据在卡片历史内核里
        // （与历史选取里的等价导入同一个函数）；这张卡本来就要单独读一次历史，判重随它一次 FFI。
        return srsImportEquivalentAny(<(SrsReviewLog, List<SrsReviewLog>)>[
          (imported, nat),
        ]).single;
      },
    );
    if (!d.write) return;
    final int t = d.anchorMs!;
    final SrsMemory? mem = _memoryOf(c.data);
    _pending.add(
      SrsReadyDraft(
        SrsLogEvent(
          SrsReviewLog(
            id: SrsIds.importAnchor(cardId, t),
            profileUid: profileUid,
            cardId: cardId,
            kind: SrsLogKind.importAnchor,
            hlc: srsImportAnchorHlc(t),
            occurredAt: t,
            timeSource: SrsTimeSource.wall,
            origin: SrsLogOrigin.anki,
            reviewType: SrsReviewType.manual,
            utcOffsetMin: srcDay.utcOffsetMin,
            dayRolloverHour: srcDay.rolloverHour,
            result: _cardState(c, lastRated, mem),
            extra: mem == null
                ? const <String, Object?>{}
                : <String, Object?>{'memAlg': SrsAlgorithm.fsrs6.wire},
          ),
        ),
      ),
    );
    tally.anchorsWritten++;
  }

  /// fushi-ext 里的一条日志 → 落到本机卡 [cardId] 上的那条。一律带 [srsForeignLogKey]：它的排序键由发生时刻派生
  /// （新代内核不收作者 HLC），与导入时刻、导入设备无关。
  SrsReviewLog _remapExtLog(SrsFushiExtLog e, String cardId) {
    final SrsReviewLog l = e.log;
    final Map<String, Object?> j = l.toJson()..[srsForeignLogKey] = true;
    if (_extSameProfile && l.cardId == cardId) return SrsReviewLog.fromJson(j);
    if (_extSameProfile && e.inLogCards) {
      // 同 profile：前身卡的身份在本 profile 下不变，日志原样落回前身卡，再补上前身链接。
      _historyLinks.add(
        SrsEditSpec(
          SrsEntityKind.card,
          cardId,
          SrsFieldKeys.cardHistoryFrom(l.cardId),
          true,
        ),
      );
      return SrsReviewLog.fromJson(j);
    }
    // 原 ID 随日志带着（[srsRemapOfKey]）：新代别名层按 `remappedLog(卡, 原 ID)` 验得上这条 ID（BUG-5930）。
    j['id'] = SrsIds.remappedLog(cardId, l.id);
    j[srsRemapOfKey] = l.id;
    if (l.revokesId != null) {
      j['revokes'] = SrsIds.remappedLog(cardId, l.revokesId!);
    }
    j['card'] = cardId;
    j['p'] = profileUid;
    return SrsReviewLog.fromJson(j);
  }

  /// [deletedAnkiCard]：挂在已删除 Anki 卡上的日志（[_importDeletedCardChunk]）给来源卡 id，随日志带着
  /// （[srsAnkiDeletedCardKey]），内核别名层才验得上 [cardId]。
  SrsReviewLog _revlogLog(
    String cardId,
    _SrcRevlog r, {
    required String id,
    required int reps,
    required int lapses,
    required int? lastRated,
    int? deletedAnkiCard,
  }) {
    final bool manual = !r.isFiltered && !r.isRating;
    return SrsReviewLog(
      id: id,
      profileUid: profileUid,
      cardId: cardId,
      kind: manual ? SrsLogKind.manual : SrsLogKind.review,
      rating: r.ease >= 1 && r.ease <= 4 ? r.ease : null,
      hlc: srsImportedRevlogHlc(r.id),
      occurredAt: r.id,
      timeSource: SrsTimeSource.wall,
      origin: SrsLogOrigin.anki,
      reviewType: SrsReviewType.fromAnki(r.type),
      durationMs: r.time,
      algorithm: 'anki',
      utcOffsetMin: srcDay.utcOffsetMin,
      dayRolloverHour: srcDay.rolloverHour,
      result: r.isFiltered
          ? null
          : _revlogResult(r, reps: reps, lapses: lapses, lastRated: lastRated),
      ankiRevlogId: r.id,
      extra: deletedAnkiCard == null
          ? const <String, Object?>{}
          : <String, Object?>{srsAnkiDeletedCardKey: deletedAnkiCard},
    );
  }

  /// 该次之后 Anki 的状态近似。
  SrsScheduleResult _revlogResult(
    _SrcRevlog r, {
    required int reps,
    required int lapses,
    required int? lastRated,
  }) {
    final int day = srcDay.dayIndexOf(r.id);
    final int? ease = r.factor > 0 ? r.factor : null;
    SrsScheduleResult review() => SrsScheduleResult(
      queue: SrsQueue.review,
      dueDay: day + max(0, r.ivl),
      scheduledDays: max(0, r.ivl),
      lastReviewedAt: lastRated,
      reps: reps,
      lapses: lapses,
      ease: ease,
    );
    SrsScheduleResult learning(SrsQueue q) => SrsScheduleResult(
      queue: q,
      dueAt: r.id + (r.ivl < 0 ? -r.ivl * 1000 : 0),
      lastReviewedAt: lastRated,
      reps: reps,
      lapses: lapses,
      ease: ease,
    );
    if (!r.isRating) {
      if (r.row.isReset) {
        return const SrsScheduleResult(queue: SrsQueue.newCard);
      }
      return r.ivl < 0 ? learning(SrsQueue.learning) : review();
    }
    return switch (r.type) {
      0 => r.ivl > 0 ? review() : learning(SrsQueue.learning),
      1 => r.ease == 1 && r.ivl <= 0 ? learning(SrsQueue.relearning) : review(),
      _ => r.ivl > 0 ? review() : learning(SrsQueue.relearning),
    };
  }

  /// 锚点结果：来源卡的状态。
  SrsScheduleResult _cardState(_SrcCard c, int? lastRated, SrsMemory? mem) {
    final SrsQueue q = switch (c.type) {
      1 => SrsQueue.learning,
      2 => SrsQueue.review,
      3 => SrsQueue.relearning,
      _ => SrsQueue.newCard,
    };
    final int due = c.odid != 0 && c.odue != 0 ? c.odue : c.due;
    int? dueDay;
    int? dueAt;
    switch (q) {
      case SrsQueue.review:
        dueDay = crtDay + due;
      case SrsQueue.learning:
      case SrsQueue.relearning:
        // queue 1 的 due 是秒级时间戳；跨天学习（queue 3）的 due 是相对 crt 的天数。
        dueAt = c.queue == 3 || due < 1000000000
            ? srcDay.dayStartMs(crtDay + due)
            : due * 1000;
      case SrsQueue.newCard:
        break;
    }
    return SrsScheduleResult(
      queue: q,
      dueDay: dueDay,
      dueAt: dueAt,
      scheduledDays: max(0, c.ivl),
      memory: mem,
      lastReviewedAt: q == SrsQueue.newCard ? null : lastRated,
      reps: c.reps,
      lapses: c.lapses,
      scheduler: srsAnchorScheduler,
      ease: c.factor > 0 ? c.factor : null,
    );
  }

  static SrsMemory? _memoryOf(String data) {
    if (data.isEmpty) return null;
    try {
      final Object? j = jsonDecode(data);
      if (j is! Map) return null;
      final Object? s = j['s'];
      final Object? d = j['d'];
      if (s is! num || d is! num) return null;
      return SrsMemory(stability: s.toDouble(), difficulty: d.toDouble());
    } on FormatException {
      return null;
    }
  }
}

/// 本批里当作新笔记攒下的一条（[_Importer._flush] 落库后按回包计入报告）。[tally]：它的卡片计数，落了才并进报告——
/// 被实体归属闸拒掉时整份不计（它的日志、卡片修改同样没落）。
final class _PendingNewNote {
  _PendingNewNote(
    this.noteId,
    this.guid,
    this.noteType,
    this.cards,
    this.cardIds,
  );

  final String noteId;
  final String guid;

  /// 来源笔记类型名（冲突报告用）。
  final String noteType;
  final int cards;

  /// 它的卡在本机的 ID：落库时日志与卡片修改按它带上笔记（[SrsDbStore.importDrafts] 的 `cardNotes`），笔记被拒时一并
  /// 不落。
  final List<String> cardIds;
  final _CardTally tally = _CardTally();
}

/// 一条笔记的卡片对导入报告的计数（[_Importer._importNote] 的卡片循环、[_Importer._importCardSchedule] 记在这里，不直接
/// 改报告）：已有笔记当场 [addTo] 报告；新笔记等落库回包，落了才并进，被实体归属闸拒掉的整份不计（BUG-5005 第二轮复核：
/// 以前直接记进报告、被拒时只退回日志数与重置数，fushi-ext 恢复数 / 校验数、锚点、未来卡等仍按已导入计）。笔记的卡
/// 计进报告的项都在这里，只此一处并进报告（来源包里卡已删除的 revlog 不属任何笔记，仍直接记报告）。
final class _CardTally {
  int reviewLogsImported = 0;
  int cardsResetToNew = 0;
  int fushiLogsRestored = 0;
  int revlogsVerifiedByExt = 0;
  int revlogsAlreadyPresent = 0;
  int revlogsNotInExt = 0;
  int anchorsWritten = 0;
  final List<int> futureCards = <int>[];

  void addTo(SrsImportReport r) {
    r
      ..reviewLogsImported += reviewLogsImported
      ..cardsResetToNew += cardsResetToNew
      ..fushiLogsRestored += fushiLogsRestored
      ..revlogsVerifiedByExt += revlogsVerifiedByExt
      ..revlogsAlreadyPresent += revlogsAlreadyPresent
      ..revlogsNotInExt += revlogsNotInExt
      ..anchorsWritten += anchorsWritten
      ..futureCards.addAll(futureCards);
  }
}
