/// 有声书包（`.fushi-audiobook`）的导入与撤销。
///
/// - [planAudiobookPackageImport]：只读清单，按书名 + 正文摘要认本机同一本，列出会替换什么、
///   缺哪些声音、有哪些本机没有的读法规则；
/// - [runAudiobookPackageImport]：解包到暂存 → 核对摘要 → 备份本机这本现有的有声书 → 落库
///   （之后不可取消）。每一步动手之前先把日志落盘；中途失败按同一份日志放回，不留半成品；
/// - [revertAudiobookPackageImport]：删掉这次新建的书，或放回被替换的有声书、选角表、未配音
///   记录；系列与读法规则也放回。导入之后又被改过（新建的书已经读过、做过书签……）的不覆盖；
/// - [recoverAudiobookPackageImports]：应用启动时把上一个进程没做完的导入 / 撤销收完。
///
/// 日志与被替换的旧有声书在 `<db>/audiobook_package/_undo/<runId>/`，只留最近
/// [kAudiobookPackageUndoKeep] 次。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/audiobook/audiobook_chapter_manifest.dart';
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/package/audiobook_package_export.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_package.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_package.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show captureAudiobookRegistration, restoreAudiobookRegistration;
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart'
    show stopMangaVolumePlayback;
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 撤销日志只留最近这么多次（被替换的有声书整份存着，占地方）。
const int kAudiobookPackageUndoKeep = 3;

/// 撤销目录里被替换下来的那份有声书。
const String _kPreviousAudio = 'previous.fushiaudio';

/// 日志的 `phase`：落库没做完 / 做完了可以撤销 / 正在撤销 / 撤销完只差删目录。
const String _kImporting = 'importing';
const String _kDone = 'done';
const String _kReverting = 'reverting';
const String _kReverted = 'reverted';

/// 判本机这本书被什么占着（原因码）；`except` = 不算这个任务自己。
typedef AudiobookPackageBusy =
    String? Function(String bookKey, {MangaAudioPackageTask? except});

enum AudiobookPackageImportAction {
  /// 本机没有这本书：连正文一起导入。
  create,

  /// 本机有同一本（书名与正文都一致）：装到它上面。
  useExisting,

  /// 本机有同名但正文不同的书：要用户同意作为新书导入。
  conflict,
}

/// 两类读法规则。
typedef AudiobookPackageRules = ({
  List<TtsPronunciationRule> pronunciation,
  List<TtsPronunciationRule> preSynthesis,
});

class AudiobookPackageImportPlan {
  const AudiobookPackageImportPlan({
    required this.packagePath,
    required this.manifest,
    required this.action,
    required this.bookKey,
    required this.localTitle,
    required this.replacesAudio,
    required this.replacesCast,
    required this.busy,
    required this.missingVoices,
    required this.newRules,
  });

  final String packagePath;
  final AudiobookPackageManifest manifest;
  final AudiobookPackageImportAction action;

  /// 本机同一本书；[AudiobookPackageImportAction.useExisting] 时非空。
  final String? bookKey;
  final String? localTitle;
  final bool replacesAudio;
  final bool replacesCast;

  /// 本机这本书现在被什么占着（原因码）；null = 没有。
  final String? busy;

  /// 本机没有的声音：不影响播放，接着制作前要装好。
  final List<AudiobookPackageVoice> missingVoices;

  /// 包里有、本机没有的读法规则。
  final AudiobookPackageRules newRules;

  bool get needsConfirm => replacesAudio || replacesCast;
  int get newRuleCount =>
      newRules.pronunciation.length + newRules.preSynthesis.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': packagePath,
    'app': manifest.app,
    'createdAt': manifest.createdAt,
    'title': manifest.title,
    'author': ?manifest.author,
    'generated': manifest.generated,
    'chapters': manifest.chapters,
    'lines': manifest.lines,
    'action': action.name,
    'bookKey': ?bookKey,
    'localTitle': ?localTitle,
    'series': ?manifest.seriesTitle,
    'replacesAudio': replacesAudio,
    'replacesCast': replacesCast,
    'needsConfirm': needsConfirm,
    'busy': ?busy,
    'missingVoices': <Object?>[
      for (final AudiobookPackageVoice v in missingVoices)
        <String, Object?>{'id': v.id, 'name': v.name},
    ],
    'newRules': <String, Object?>{
      TtsTextRuleKind.pronunciation.name: <Object?>[
        for (final TtsPronunciationRule r in newRules.pronunciation) r.toJson(),
      ],
      TtsTextRuleKind.preSynthesis.name: <Object?>[
        for (final TtsPronunciationRule r in newRules.preSynthesis) r.toJson(),
      ],
    },
  };
}

/// 读包清单（不解包）定计划。[asNew] = 同名但正文不同时作为新书导入。包不对抛
/// [MediaPackageException]（`not_found` / `package_invalid` / `package_too_new`）。
Future<AudiobookPackageImportPlan> planAudiobookPackageImport(
  AudioProductionHost host,
  String packagePath, {
  required TtsTextRulesStore rules,
  bool asNew = false,
  Set<String> availableVoices = const <String>{},
  required String? Function(String bookKey) busy,
}) async {
  if (!await File(packagePath).exists()) {
    throw MediaPackageException('not_found', '包文件不存在：$packagePath');
  }
  final AudiobookPackageManifest manifest;
  try {
    manifest = AudiobookPackageManifest.decode(
      await readMediaPackageText(packagePath, AudiobookPackagePaths.manifest),
    );
  } on AudiobookPackageFormatException catch (e) {
    throw e.code == 'too_new'
        ? const MediaPackageException(
            'package_too_new',
            '这个包是更新版本的 Fushi 导出的，先升级再导入',
          )
        : MediaPackageException('package_invalid', '不是有效的有声书包（${e.message}）');
  }
  final FushiDatabase db = host.database;
  final ({String? same, String? sameTitle}) local = await _matchLocal(
    host,
    manifest,
  );
  final String? bookKey = local.same;
  final String? shown = bookKey ?? local.sameTitle;
  return AudiobookPackageImportPlan(
    packagePath: packagePath,
    manifest: manifest,
    action: bookKey != null
        ? AudiobookPackageImportAction.useExisting
        : local.sameTitle != null && !asNew
        ? AudiobookPackageImportAction.conflict
        : AudiobookPackageImportAction.create,
    bookKey: bookKey,
    localTitle: shown == null ? null : (await db.getEpubBook(shown))?.title,
    replacesAudio:
        bookKey != null &&
        await AudiobookRepository(db).registrationForBook(bookKey) != null,
    replacesCast:
        bookKey != null && await ttsCastStoreFor(host).exists(bookKey),
    busy: bookKey == null ? null : busy(bookKey),
    missingVoices: <AudiobookPackageVoice>[
      for (final AudiobookPackageVoice v in manifest.voices)
        if (!availableVoices.contains(v.id)) v,
    ],
    newRules: await _newRules(rules, packagePath),
  );
}

/// 本机同一本（书名与正文都一致），与只是同名的一本。重名导入时书名带后缀，所以书名按前缀
/// 粗筛，是不是同一本只看正文摘要。
Future<({String? same, String? sameTitle})> _matchLocal(
  AudioProductionHost host,
  AudiobookPackageManifest manifest,
) async {
  // 导入后的书名取自 EPUB，导出端书架上的书名可能带后缀或改过：两个都参与粗筛。
  final Set<String> titles = <String>{
    manifest.title.trim(),
    manifest.epubTitle.trim(),
  };
  String? sameTitle;
  for (final EpubBookRow row in await host.database.getAllEpubBooks()) {
    if (BookFormat.parseOrEpub(row.format) != BookFormat.epub) continue;
    if (!titles.any(row.title.trim().startsWith)) continue;
    final CastAvatarOrigin? origin = await castAvatarOriginOf(
      host,
      row.bookKey,
    );
    if (origin?.content == manifest.content) {
      return (same: row.bookKey, sameTitle: sameTitle);
    }
    if (titles.contains(row.title.trim())) sameTitle ??= row.bookKey;
  }
  return (same: null, sameTitle: sameTitle);
}

Future<AudiobookPackageRules> _newRules(
  TtsTextRulesStore store,
  String packagePath,
) async {
  Object? raw;
  try {
    raw = jsonDecode(
      await readMediaPackageText(packagePath, AudiobookPackagePaths.rules) ??
          'null',
    );
  } on FormatException {
    raw = null;
  }
  List<TtsPronunciationRule> fresh(TtsTextRuleKind kind) {
    final Object? rules = raw is Map ? raw[kind.name] : null;
    if (rules is! List) return const <TtsPronunciationRule>[];
    return _unknownRules(store, kind, <TtsPronunciationRule>[
      for (final Object? r in rules) ?TtsPronunciationRule.fromJson(r),
    ]);
  }

  return (
    pronunciation: fresh(TtsTextRuleKind.pronunciation),
    preSynthesis: fresh(TtsTextRuleKind.preSynthesis),
  );
}

/// [rules] 里本机现在没有的；同一个写法本机已有规则时以本机的为准。
List<TtsPronunciationRule> _unknownRules(
  TtsTextRulesStore store,
  TtsTextRuleKind kind,
  List<TtsPronunciationRule> rules,
) {
  final Set<String> known = <String>{
    for (final TtsPronunciationRule r in store.load(kind)) r.written,
  };
  return <TtsPronunciationRule>[
    for (final TtsPronunciationRule r in rules)
      if (known.add(r.written)) r,
  ];
}

/// 按 [plan] 导入时要占住的书。
Set<String> audiobookPackageImportClaims(AudiobookPackageImportPlan plan) =>
    <String>{
      mangaPackageContentClaim(plan.manifest.content),
      if (plan.bookKey case final String key) mangaPackageBookClaim(key),
    };

Directory _undoDir(AudioProductionHost host, String runId) =>
    Directory(p.join(audiobookPackageRoot(host).path, '_undo', runId));

/// 按 [plan] 导入。[rules] 是全局读法规则；[addRules] = 把 [AudiobookPackageImportPlan.newRules] 加进全局规则。
/// [onCommit] 在开始落库时调一次，[onCreated] 在新书建好后调。返回结果，`runId` 供撤销。
Future<Map<String, Object?>> runAudiobookPackageImport(
  AudioProductionHost host,
  AudiobookPackageImportPlan plan, {
  required TtsTextRulesStore rules,
  required String runId,
  bool addRules = false,
  required String? Function(String bookKey) busy,
  void Function(String phase, double? progress)? onProgress,
  void Function()? onCommit,
  void Function(String bookKey)? onCreated,
  MediaPackageCancelToken? cancel,
}) async {
  if (plan.action == AudiobookPackageImportAction.conflict) {
    throw const MediaPackageException('conflict', '本机有同名但正文不同的书');
  }
  final Directory staging = Directory(
    p.join(audiobookPackageRoot(host).path, '.import-$runId'),
  );
  final Directory undo = _undoDir(host, runId);
  bool committed = false;
  try {
    onProgress?.call('extracting', 0);
    final int total = await mediaPackageUncompressedBytes(plan.packagePath);
    int extracted = 0;
    await extractMediaPackageZip(
      zipPath: plan.packagePath,
      outputDir: staging.path,
      cancel: cancel,
      onBytes: (int delta) {
        extracted += delta;
        onProgress?.call('extracting', total <= 0 ? null : extracted / total);
      },
    );
    cancel?.throwIfCancelled();
    onProgress?.call('verifying', null);
    if (!await mediaPackageGroupMatches(
      stagingDir: staging.path,
      groupDir: AudiobookPackagePaths.book,
      files: plan.manifest.files,
    )) {
      throw const MediaPackageException(
        'package_corrupt',
        '文件与包清单对不上（包损坏或被改过）',
      );
    }
    cancel?.throwIfCancelled();
    await undo.create(recursive: true);
    final _Import import = _Import(host, plan, rules, staging, undo, addRules);
    // 本机这本现有的有声书先整份存下来：装新的那一步会回收它的文件。
    await import.backUp();
    cancel?.throwIfCancelled();

    // 计划之后本机可能变了：别处刚导入过同一本，或这本又开始制作。
    if ((await _matchLocal(host, plan.manifest)).same != plan.bookKey) {
      throw const MediaPackageException('plan_stale', '读包之后本机的书变了，重新打开包再导入');
    }
    if (plan.bookKey case final String key) {
      if (busy(key) case final String code) {
        throw MediaPackageException(code, audiobookPackageBusyMessage(code));
      }
    }
    onCommit?.call();
    onProgress?.call('importing', null);
    committed = true;
    final Map<String, Object?> result;
    try {
      result = await import.commit(onCreated);
    } catch (e, stack) {
      await _rollBack(host, rules, staging, undo, import.journal, e, stack);
      if (e is FormatException || e is SyncAssetPackageIncompleteException) {
        Error.throwWithStackTrace(
          MediaPackageException('package_corrupt', '包里的内容不完整：$e'),
          stack,
        );
      }
      rethrow;
    }
    try {
      await _pruneUndo(host, keep: runId);
    } on Object catch (e, stack) {
      // 清旧撤销记录失败不影响这次导入。
      ErrorLogService.instance.log('AudiobookPackage.pruneUndo', e, stack);
    }
    return <String, Object?>{'runId': runId, ...result};
  } catch (_) {
    if (!committed && await undo.exists()) await undo.delete(recursive: true);
    rethrow;
  } finally {
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

/// 落库半途失败（[error]）：按日志放回。放不回去时抛 `rollback_failed`，日志留着，用户可以再点
/// 撤销，下次启动也会接着放（[recoverAudiobookPackageImports]）。
Future<void> _rollBack(
  AudioProductionHost host,
  TtsTextRulesStore rules,
  Directory staging,
  Directory undo,
  Map<String, Object?> journal,
  Object error,
  StackTrace stack,
) async {
  try {
    // 失败常因为磁盘满：先把暂存腾出来。
    if (await staging.exists()) await staging.delete(recursive: true);
    await _revert(host, rules, undo, journal, force: true);
  } on Object catch (e, revertStack) {
    ErrorLogService.instance
      ..log('AudiobookPackage.import', error, stack)
      ..log('AudiobookPackage.rollBack', e, revertStack);
    Error.throwWithStackTrace(
      MediaPackageException(
        'rollback_failed',
        '导入失败（$error），原来的内容也没能全部放回（$e）；下次启动会接着放回',
      ),
      stack,
    );
  }
}

/// 在任务表里起一个导入（任务 id 就是撤销用的 runId）。同一个包或同一本书已被占用时同步抛
/// [MediaPackageException]。
MangaAudioPackageTask startAudiobookPackageImport(
  AudioProductionHost host,
  AudiobookPackageImportPlan plan, {
  required MangaAudioPackageTasks tasks,
  required TtsTextRulesStore rules,
  required bool addRules,
  required AudiobookPackageBusy busy,
  Map<String, Object?> Function(Map<String, Object?> result)? resultOf,
}) => tasks.start(
  kind: MangaAudioPackageTaskKind.import,
  path: plan.packagePath,
  claims: audiobookPackageImportClaims(plan),
  run: (MangaAudioPackageTask task) async {
    final Map<String, Object?> result = await runAudiobookPackageImport(
      host,
      plan,
      rules: rules,
      runId: task.id.value,
      addRules: addRules,
      busy: (String bookKey) => busy(bookKey, except: task),
      onProgress: task.report,
      onCommit: task.markCommitting,
      onCreated: task.claimVolume,
      cancel: task.cancelToken,
    );
    return resultOf?.call(result) ?? result;
  },
);

/// 一次导入的落库。每一步动手之前先把前态与要做的事记进 [journal] 并落盘（进程随时可能被杀），
/// 撤销、失败回滚与启动时的恢复用同一份。
class _Import {
  _Import(
    this.host,
    this.plan,
    this.rules,
    this.staging,
    this.undo,
    this.addRules,
  );

  final AudioProductionHost host;
  final AudiobookPackageImportPlan plan;
  final TtsTextRulesStore rules;
  final Directory staging;
  final Directory undo;
  final bool addRules;
  final Map<String, Object?> journal = <String, Object?>{};

  Future<void> saveJournal() => _writeJournal(undo, journal);

  Future<void> backUp() async {
    final String? bookKey = plan.bookKey;
    if (bookKey == null) return;
    final FushiDatabase db = host.database;
    // 只剩配对行、没有 audiobooks 行的书也有有声书（按身份认）。
    final Audiobook? current = await AudiobookRepository(
      db,
    ).registrationForBook(bookKey);
    if (current == null) return;
    Future<SrtBookRow?> paired() async => (await loadAudiobookIdentityRows(
      db,
      audiobookIdForBook(bookKey),
    ))?.srtBook;
    SrtBookRow? srt = await paired();
    if (srt == null) {
      // 旧库里缺配对行的有声书：备份按配对行打包，先补上（装新的那一步本来也会建）。
      await writeEpubBackedSrtBook(
        db: db,
        bookKey: bookKey,
        title: plan.localTitle ?? plan.manifest.title,
        author: null,
        srtPath: current.alignmentPath,
        audioPaths: current.audioPaths ?? const <String>[],
      );
      srt = (await paired())!;
    }
    // 有文件缺了也备份：其余的照样要能放回。
    await SyncAssetPackageService(db: db).exportAudioDatabasePackage(
      srtBookUid: srt.uid,
      outputFile: File(p.join(undo.path, _kPreviousAudio)),
      bookKey: bookKey,
    );
  }

  /// 暂存里的一份 JSON；没有这一份为 null，内容坏了抛 [FormatException]。
  Future<Object?> _read(String name) async {
    final File file = File(p.join(staging.path, name));
    if (!await file.exists()) return null;
    if (await file.length() > kMediaPackageMaxTextBytes) {
      throw FormatException('$name 过大');
    }
    return jsonDecode(utf8.decode(await file.readAsBytes()));
  }

  Future<Map<String, Object?>> commit(
    void Function(String bookKey)? onCreated,
  ) async {
    final FushiDatabase db = host.database;
    final Object? castJson = await _read(AudiobookPackagePaths.cast);
    final Object? seriesJson = await _read(AudiobookPackagePaths.series);
    final Object? voicingJson = await _read(AudiobookPackagePaths.voicing);

    final TtsCastStore casts = ttsCastStoreFor(host);
    final CastVoicingStore voicings = ttsVoicingStoreFor(host);
    journal['phase'] = _kImporting;
    final bool created = plan.bookKey == null;
    final String bookKey;
    if (plan.bookKey case final String key) {
      bookKey = key;
    } else {
      // 同名书的正文丢了时，默认策略会就地恢复那一本；这里必须真的新建，撤销才不会删掉它。
      bookKey = await EpubImporter.importFromPath(
        db: db,
        filePath: _path(AudiobookPackagePaths.epub),
        fileName: '${plan.manifest.epubTitle}.epub',
        policy: const DuplicatePolicy.suffix(restoreMissing: false),
        // 建书与补记 uid 之间被杀，恢复时靠键 + 导入时刻认出这本新书。
        beforeInsert: (String bookKey, int importedAt) {
          journal
            ..['bookKey'] = bookKey
            ..['created'] = true
            ..['importedAt'] = importedAt;
          return saveJournal();
        },
      );
      journal['uid'] = (await db.getEpubBook(bookKey))!.uid;
    }
    journal
      ..['bookKey'] = bookKey
      ..['created'] = created
      ..['before'] = await captureAudiobookRegistration(db, bookKey)
      ..['beforeRevision'] = await _audioFingerprint(db, bookKey)
      ..['castBefore'] = await casts.exists(bookKey)
          ? (await casts.load(bookKey)).toJson()
          : null
      ..['voicingBefore'] = (await voicings.load(bookKey)).toJson();
    await saveJournal();
    if (created) onCreated?.call(bookKey);
    await stopMangaVolumePlayback(host, bookKey);

    // 音频、时间轴、封面与各章清单：整套换过去，失败时旧的一套原样还在。
    await SyncAssetPackageService(db: db).importAudioDatabasePackage(
      packageFile: File(_path(AudiobookPackagePaths.audio)),
      audioDatabaseRoot: await _audiobookRoot(bookKey),
      bookKeyOverride: bookKey,
      stopPlayback: true,
    );
    journal['revision'] = await _audioFingerprint(db, bookKey);

    final TtsCast? cast = castJson == null ? null : TtsCast.fromJson(castJson);
    final SeriesCastProfile? series = SeriesCastProfile.fromJson(seriesJson);
    final CastAvatarImport avatars = await CastAvatarImport.open(
      host,
      stagingDir: staging,
      layers: <CastAvatars>[?cast?.avatars, ?series?.voices.avatars],
      volumes: <String, CastAvatarPackageVolume>{
        AudiobookPackagePaths.volumeId: (
          bookKey: bookKey,
          origin: plan.manifest.origin,
        ),
      },
    );
    void localize(CastAvatars layer) {
      final CastAvatars local = avatars.unpack(layer);
      layer
        ..clear()
        ..addAll(local);
    }

    if (cast != null) localize(cast.avatars);
    final List<String> used = cast == null
        ? const <String>[]
        : avatars.usedBy(<CastAvatars>[cast.avatars]);
    journal
      ..['avatarFiles'] = used
      ..['castAfter'] = cast?.toJson();
    await saveJournal();
    if (cast == null) {
      await casts.delete(bookKey);
    } else {
      await avatars.install(used);
      await casts.save(bookKey, cast);
    }
    await voicings.save(bookKey, CastVoicingLedger.fromJson(voicingJson));

    if (plan.manifest.seriesTitle case final String title) {
      if (series != null) localize(series.voices.avatars);
      final List<Map<String, Object?>> entries = <Map<String, Object?>>[];
      journal['series'] = entries;
      await importPackageSeries(
        host,
        title: title.trim().isEmpty ? plan.manifest.title : title,
        incoming: series,
        members: <PackageSeriesMember>[(bookKey: bookKey, created: created)],
        avatars: avatars,
        journal: entries,
        order: (List<String> books) => _order(books, bookKey),
        onJournal: saveJournal,
      );
    }

    int rulesAdded = 0;
    if (addRules) {
      final Map<TtsTextRuleKind, List<TtsPronunciationRule>> fresh =
          <TtsTextRuleKind, List<TtsPronunciationRule>>{
            TtsTextRuleKind.pronunciation: _unknownRules(
              rules,
              TtsTextRuleKind.pronunciation,
              plan.newRules.pronunciation,
            ),
            TtsTextRuleKind.preSynthesis: _unknownRules(
              rules,
              TtsTextRuleKind.preSynthesis,
              plan.newRules.preSynthesis,
            ),
          };
      journal['rules'] = <String, Object?>{
        for (final MapEntry<TtsTextRuleKind, List<TtsPronunciationRule>> e
            in fresh.entries)
          e.key.name: <Object?>[
            for (final TtsPronunciationRule r in e.value) r.toJson(),
          ],
      };
      await saveJournal();
      for (final MapEntry<TtsTextRuleKind, List<TtsPronunciationRule>> e
          in fresh.entries) {
        if (e.value.isEmpty) continue;
        await rules.save(e.key, <TtsPronunciationRule>[
          ...rules.load(e.key),
          ...e.value,
        ]);
        rulesAdded += e.value.length;
      }
    }
    // 先让库里的改动落盘，再说「做完了」。
    await db.flushCommitsToDisk();
    journal['phase'] = _kDone;
    await saveJournal();
    return <String, Object?>{
      'bookKey': bookKey,
      'title': (await db.getEpubBook(bookKey))?.title ?? plan.manifest.title,
      'created': created,
      'replacedAudio': plan.replacesAudio,
      'replacedCast': plan.replacesCast,
      'lines': plan.manifest.lines,
      'rulesAdded': rulesAdded,
    };
  }

  String _path(String name) => p.join(staging.path, p.joinAll(name.split('/')));

  /// 包里各卷的先后，换成本机系列 [books] 里对得上的书。
  Future<List<String>> _order(List<String> books, String imported) async {
    final Map<String, CastAvatarOrigin> local =
        await castAvatarOriginCandidates(
          host,
          books,
          plan.manifest.seriesVolumes.toSet(),
        );
    final List<String> ordered = <String>[
      for (final CastAvatarOrigin volume in plan.manifest.seriesVolumes)
        if (volume == plan.manifest.origin)
          imported
        else
          for (final MapEntry<String, CastAvatarOrigin> e in local.entries)
            if (volume.matches(e.value)) e.key,
    ];
    return ordered.contains(imported)
        ? ordered.toSet().toList()
        : <String>[imported];
  }
}

/// 有声书持久目录的根（各书的目录都在它下面）。
Future<Directory> _audiobookRoot(String bookKey) async =>
    (await AudiobookStorage.persistDirOf(bookKey)).parent;

/// 撤销一次导入。撤销期间在 [tasks] 里占住这本书，标注 / 制作 / 导出 / 播放替换都插不进来。
Future<MediaPackageUndoResult> revertAudiobookPackageImport(
  AudioProductionHost host,
  String runId, {
  required TtsTextRulesStore rules,
  required MangaAudioPackageTasks tasks,
  required AudiobookPackageBusy busy,
}) async {
  final Directory undo = _undoDir(host, runId);
  final Map<String, Object?>? journal = await _readJournal(undo);
  if (journal == null || journal['phase'] == _kReverted) {
    return _undoGone;
  }
  try {
    return await _claimed(tasks, undo, journal, (
      MangaAudioPackageTask task,
    ) async {
      if (busy('${journal['bookKey']}', except: task) case final String code) {
        throw MediaPackageException(code, audiobookPackageBusyMessage(code));
      }
      // 占到之后重读：等的工夫别处可能已经撤销过。
      final Map<String, Object?>? now = await _readJournal(undo);
      if (now == null || now['phase'] == _kReverted) return _undoGone;
      return _revert(host, rules, undo, now, force: now['phase'] != _kDone);
    });
  } on MediaPackageException catch (e) {
    return (status: 'failed', message: e.message);
  }
}

const MediaPackageUndoResult _undoGone = (
  status: 'superseded',
  message: '这次导入的撤销记录已不在（已撤销或已清理）',
);

/// 在任务表里占住日志里那本书跑 [body]（不可取消）；已被占用时抛 [MediaPackageException]。
Future<T> _claimed<T>(
  MangaAudioPackageTasks tasks,
  Directory undo,
  Map<String, Object?> journal,
  Future<T> Function(MangaAudioPackageTask task) body,
) {
  final Completer<T> done = Completer<T>();
  tasks.start(
    kind: MangaAudioPackageTaskKind.import,
    path: undo.path,
    claims: <String>{
      if (journal['bookKey'] case final String key) mangaPackageBookClaim(key),
    },
    run: (MangaAudioPackageTask task) async {
      task.markCommitting();
      try {
        done.complete(await body(task));
      } on Object catch (e, stack) {
        done.completeError(e, stack);
        rethrow;
      }
      return const <String, Object?>{};
    },
  );
  return done.future;
}

/// 应用启动时调一次：上一个进程没做完的导入 / 撤销按日志放回，清掉没人用的暂存目录。返回放回了
/// 几次（书架要重读）。放不回去的记进错误日志，日志留着，下次再试。
Future<int> recoverAudiobookPackageImports(
  AudioProductionHost host, {
  required TtsTextRulesStore rules,
  required MangaAudioPackageTasks tasks,
}) async {
  final Directory root = audiobookPackageRoot(host);
  if (!await root.exists()) return 0;
  bool running(String runId) => tasks.byId(runId)?.isTerminal == false;
  int recovered = 0;
  for (final FileSystemEntity e in await root.list().toList()) {
    final String name = p.basename(e.path);
    for (final String prefix in const <String>['.import-', '.export-']) {
      if (e is! Directory ||
          !name.startsWith(prefix) ||
          running(name.substring(prefix.length))) {
        continue;
      }
      final Directory staging = e;
      try {
        await staging.delete(recursive: true);
      } on FileSystemException catch (e, stack) {
        // 清不掉只是占地方，不能挡住后面的放回。
        ErrorLogService.instance.log('AudiobookPackage.sweep', e, stack);
      }
    }
  }
  final Directory undos = Directory(p.join(root.path, '_undo'));
  if (!await undos.exists()) return recovered;
  final List<FileSystemEntity> runs = await undos.list().toList();
  for (final Directory undo in runs.whereType<Directory>()) {
    if (running(p.basename(undo.path))) continue;
    try {
      final Map<String, Object?>? journal = await _readJournal(undo);
      // 没有日志 = 还没开始落库就被杀了；撤销完的只差删目录。
      if (journal == null || journal['phase'] == _kReverted) {
        await undo.delete(recursive: true);
      } else if (journal['phase'] != _kDone) {
        await _claimed(
          tasks,
          undo,
          journal,
          (MangaAudioPackageTask _) =>
              _revert(host, rules, undo, journal, force: true),
        );
        recovered++;
      }
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('AudiobookPackage.recover', e, stack);
    }
  }
  return recovered;
}

Future<void> _writeJournal(Directory undo, Map<String, Object?> journal) async {
  final File part = File(p.join(undo.path, 'journal.json.part'));
  await part.writeAsString(jsonEncode(journal), flush: true);
  await part.rename(p.join(undo.path, 'journal.json'));
}

/// 撤销日志；没有这份文件为 null，内容坏了抛 [FormatException]。
Future<Map<String, Object?>?> _readJournal(Directory undo) async {
  final File file = File(p.join(undo.path, 'journal.json'));
  if (!await file.exists()) return null;
  final Object? raw = jsonDecode(await file.readAsString());
  return parseUntrusted(
    'audiobook package undo journal',
    raw,
    (Object? json) => Map<String, Object?>.from(json as Map<Object?, Object?>),
  );
}

/// 日志里的一个数组（没有这一项为空）；不是数组抛 [FormatException]。
List<Object?> _journalList(Map<String, Object?> journal, String key) =>
    parseUntrusted(
      'audiobook package undo journal $key',
      journal[key],
      (Object? json) => (json as List<Object?>?) ?? const <Object?>[],
    );

/// 按 [journal] 放回。[force] = 没做完的导入 / 撤销（失败回滚、启动时恢复）：做到哪步放到哪步，
/// 可以重来；false = 用户撤销一次做完的导入，这本书之后又被改过就一点都不动。
Future<MediaPackageUndoResult> _revert(
  AudioProductionHost host,
  TtsTextRulesStore store,
  Directory undo,
  Map<String, Object?> journal, {
  required bool force,
}) async {
  final FushiDatabase db = host.database;
  final TtsCastStore casts = ttsCastStoreFor(host);
  final CastVoicingStore voicings = ttsVoicingStoreFor(host);
  // 导入之后被改过、没有放回的部分。
  final List<String> kept = <String>[];
  if (journal['bookKey'] case final String bookKey) {
    final bool created = journal['created'] == true;
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (created &&
        journal['uid'] == null &&
        row != null &&
        row.importedAt == journal['importedAt']) {
      // 建好书、还没补记 uid 就被打断。
      journal['uid'] = row.uid;
    }
    final String? revision = await _audioFingerprint(db, bookKey);
    final String? castNow = await casts.exists(bookKey)
        ? jsonEncode((await casts.load(bookKey)).toJson())
        : null;
    String? encoded(String key) =>
        journal[key] == null ? null : jsonEncode(journal[key]);
    // 新建的书：读过、做过书签、听过、改过样式……就不能连书一起删。
    final bool used =
        created &&
        row != null &&
        (!await db.canUndoBookInsert(
              bookKey,
              uid: '${journal['uid']}',
              importedAt:
                  parseUntrusted(
                    'audiobook package undo journal importedAt',
                    journal['importedAt'],
                    (Object? json) => (json as num?)?.toInt(),
                  ) ??
                  -1,
              withAudiobook: true,
            ) ||
            await AudiobookRepository(db).readPositionMs(bookKey) > 0);
    final bool edited =
        !force &&
        (revision != journal['revision'] || castNow != encoded('castAfter'));
    if (used || edited) {
      if (force) {
        // 没做完就已经被用起来了：留着，不再当作没做完。
        journal['phase'] = _kDone;
        await _writeJournal(undo, journal);
      }
      return (status: 'superseded', message: '导入之后这本书又被用过或改过，没有覆盖');
    }
    if (!force) {
      journal['phase'] = _kReverting;
      await _writeJournal(undo, journal);
    }
    await stopMangaVolumePlayback(host, bookKey);
    for (final Object? entry in _journalList(journal, 'series')) {
      if (entry is! Map) continue;
      kept.addAll(
        await revertPackageSeries(
          host,
          Map<String, Object?>.from(entry),
          keptBooks: const <String>{},
          deletedBooks: <String>{if (created) bookKey},
        ),
      );
    }
    if (created) {
      await AudiobookRepository(
        db,
      ).deleteAudiobookIdentity(audiobookIdForBook(bookKey));
      await casts.delete(bookKey);
      await voicings.save(bookKey, CastVoicingLedger());
      if (row != null) {
        await db.deleteEpubBook(bookKey);
        await deleteEpubImageIndexCache(
          rootRegistry.localPathOrEmpty(row.extractDir),
        );
      }
    } else {
      // 还是导入前那一份（没换过、或上一次已经放回过）就不用动；换上包里那份之后又被改过的留着。
      final Object? installed = journal['revision'];
      if (revision == journal['beforeRevision']) {
        // 不用动。
      } else if (installed != null && revision != installed) {
        kept.add(bookKey);
      } else {
        await _restoreAudio(host, undo, bookKey, journal['before']);
      }
      if (journal.containsKey('castAfter') &&
          castNow != encoded('castBefore')) {
        if (castNow != encoded('castAfter')) {
          kept.add(bookKey);
        } else {
          final Object? before = journal['castBefore'];
          before == null
              ? await casts.delete(bookKey)
              : await casts.save(bookKey, TtsCast.fromJson(before));
        }
      }
      if (!kept.contains(bookKey)) {
        await voicings.save(
          bookKey,
          CastVoicingLedger.fromJson(journal['voicingBefore']),
        );
      }
    }
    await deleteUnusedCastAvatars(
      host,
      _journalList(journal, 'avatarFiles').whereType<String>(),
      await _avatarLayers(host, bookKey),
    );
  }
  final Object? addedRules = journal['rules'];
  if (addedRules is Map) {
    for (final TtsTextRuleKind kind in TtsTextRuleKind.values) {
      final Object? added = addedRules[kind.name];
      if (added is! List || added.isEmpty) continue;
      final Set<String> gone = <String>{
        for (final Object? r in added) jsonEncode(r),
      };
      await store.save(kind, <TtsPronunciationRule>[
        for (final TtsPronunciationRule r in store.load(kind))
          if (!gone.contains(jsonEncode(r.toJson()))) r,
      ]);
    }
  }
  // 撤销记录与备份只有这一份：撤回的内容先落盘再删。先标成「撤销完」，删到一半被杀也不会拿着
  // 残缺的备份再放一遍。
  await db.flushCommitsToDisk();
  journal['phase'] = _kReverted;
  await _writeJournal(undo, journal);
  await undo.delete(recursive: true);
  return kept.isEmpty
      ? (status: 'done', message: '已撤销导入')
      : (status: 'partial', message: '已撤销导入；之后又被改过的部分（系列设置等）保留现状');
}

/// 这本书现在的有声书是哪一份：时间轴、各音频文件的名字与大小、各章清单。不看所在目录——每次
/// 安装都换一个版本目录，按路径比会把「撤销后一次导入、又回到前一次那份」当成被改过。没有有声书
/// 为 null。
Future<String?> _audioFingerprint(FushiDatabase db, String bookKey) async {
  final Audiobook? book = await AudiobookRepository(
    db,
  ).registrationForBook(bookKey);
  if (book == null) return null;
  final List<Object?> audio = <Object?>[];
  for (final String path in book.audioPaths ?? const <String>[]) {
    final File file = File(path);
    final File chapter = File(audiobookChapterManifestOf(path));
    audio.add(<Object?>[
      p.basename(path),
      await file.exists() ? await file.length() : null,
      await chapter.exists() ? await chapter.readAsString() : null,
    ]);
  }
  final String content = jsonEncode(<Object?>[
    book.alignmentFormat,
    audio,
    for (final AudioCueRow c in await db.getCuesForBook(bookKey))
      <Object?>[
        c.chapterHref,
        c.sentenceIndex,
        c.textFragmentId,
        c.cueText,
        c.startMs,
        c.endMs,
        c.audioFileIndex,
      ],
  ]);
  return '${sha1.convert(utf8.encode(content))}';
}

/// 放回被替换的有声书。
Future<void> _restoreAudio(
  AudioProductionHost host,
  Directory undo,
  String bookKey,
  Object? before,
) async {
  final FushiDatabase db = host.database;
  final Map<String, Object?> snapshot = before is Map
      ? Map<String, Object?>.from(before)
      : const <String, Object?>{};
  final File previous = File(p.join(undo.path, _kPreviousAudio));
  if (await previous.exists()) {
    await SyncAssetPackageService(db: db).importAudioDatabasePackage(
      packageFile: previous,
      audioDatabaseRoot: await _audiobookRoot(bookKey),
      bookKeyOverride: bookKey,
      stopPlayback: true,
      keepMissing: true,
    );
    final Audiobook? restored = await AudiobookRepository(
      db,
    ).registrationForBook(bookKey);
    if (snapshot['exists'] == true &&
        (restored?.audioPaths ?? const <String>[]).isEmpty) {
      // 导入之前就一个音频都找不到（目录登记、盘没接上）：把原来的登记写回去，对齐文件用刚放回的。
      final Map<String, Object?> now = await captureAudiobookRegistration(
        db,
        bookKey,
      );
      await restoreAudiobookRegistration(db, bookKey, <String, Object?>{
        ...snapshot,
        'storedAlignmentPath': now['storedAlignmentPath'],
      });
    }
  } else {
    await AudiobookRepository(
      db,
    ).deleteAudiobookIdentity(audiobookIdForBook(bookKey));
    return;
  }
  final Object? position = snapshot['positionMs'];
  await AudiobookRepository(db).updatePositionMs(
    bookKey: bookKey,
    positionMs: position is int ? position : 0,
  );
}

/// 这本书现在用到头像的几层。
Future<List<CastAvatars>> _avatarLayers(
  AudioProductionHost host,
  String bookKey,
) async {
  final String? seriesKey = await resolveSeriesKey(host, bookKey);
  return <CastAvatars>[
    (await ttsCastStoreFor(host).load(bookKey)).avatars,
    if (seriesKey != null)
      (await seriesCastStoreFor(host).load(seriesKey)).voices.avatars,
  ];
}

/// 只留最近几次的撤销记录；清掉的那几次，被替换的选角表用过、现在没人用的头像一并删。
Future<void> _pruneUndo(
  AudioProductionHost host, {
  required String keep,
}) async {
  final Directory root = _undoDir(host, keep).parent;
  final List<(DateTime, Directory)> runs =
      <(DateTime, Directory)>[
        await for (final FileSystemEntity e in root.list())
          if (e is Directory && p.basename(e.path) != keep)
            ((await e.stat()).modified, e),
      ]..sort(
        ((DateTime, Directory) a, (DateTime, Directory) b) =>
            b.$1.compareTo(a.$1),
      );
  for (final (_, Directory run) in runs.skip(kAudiobookPackageUndoKeep - 1)) {
    final Map<String, Object?>? journal = await _readJournal(run);
    // 没做完的那次还要靠它放回，不能清。
    if (journal != null && journal['phase'] != _kDone) continue;
    await run.delete(recursive: true);
    if (journal == null || journal['castBefore'] == null) continue;
    await deleteUnusedCastAvatars(
      host,
      castAvatarFiles(<CastAvatars>[
        TtsCast.fromJson(journal['castBefore']).avatars,
      ]),
      await _avatarLayers(host, '${journal['bookKey']}'),
    );
  }
}
