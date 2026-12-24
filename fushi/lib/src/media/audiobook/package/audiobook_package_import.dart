/// 有声书包（`.fushi-audiobook`）的导入与撤销。
///
/// - [planAudiobookPackageImport]：只读清单，按书名 + 正文摘要认本机同一本，列出会替换什么、
///   缺哪些声音、有哪些本机没有的读法规则；
/// - [runAudiobookPackageImport]：解包到暂存 → 核对摘要 → 备份本机这本现有的有声书 → 落库
///   （之后不可取消）。落库中途失败按同一份日志放回，不留半成品；
/// - [revertAudiobookPackageImport]：删掉这次新建的书，或放回被替换的有声书、选角表、未配音
///   记录；系列与读法规则也放回。导入之后又被改过的不覆盖。
///
/// 日志与被替换的旧有声书在 `<db>/audiobook_package/_undo/<runId>/`，只留最近
/// [kAudiobookPackageUndoKeep] 次。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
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
    show
        audiobookRegistrationRevision,
        captureAudiobookRegistration,
        restoreAudiobookRegistration;
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart'
    show mangaPackageBookClaim, mangaPackageContentClaim;
import 'package:fushi/src/media/package/media_package_io.dart';

/// 撤销日志只留最近这么多次（被替换的有声书整份存着，占地方）。
const int kAudiobookPackageUndoKeep = 3;

/// 撤销目录里被替换下来的那份有声书。
const String _kPreviousAudio = 'previous.fushiaudio';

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
        bookKey != null && await db.getAudiobookByBookKey(bookKey) != null,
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
  final String title = manifest.title.trim();
  String? sameTitle;
  for (final EpubBookRow row in await host.database.getAllEpubBooks()) {
    if (BookFormat.parseOrEpub(row.format) != BookFormat.epub) continue;
    if (!row.title.trim().startsWith(title)) continue;
    final CastAvatarOrigin? origin = await castAvatarOriginOf(
      host,
      row.bookKey,
    );
    if (origin?.content == manifest.content) {
      return (same: row.bookKey, sameTitle: sameTitle);
    }
    if (row.title.trim() == title) sameTitle ??= row.bookKey;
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
    // 同一个写法本机已有规则时以本机的为准。
    final Set<String> known = <String>{
      for (final TtsPronunciationRule r in store.load(kind)) r.written,
    };
    return <TtsPronunciationRule>[
      for (final Object? r in rules)
        if (TtsPronunciationRule.fromJson(r)
            case final TtsPronunciationRule rule when known.add(rule.written))
          rule,
    ];
  }

  return (
    pronunciation: fresh(TtsTextRuleKind.pronunciation),
    preSynthesis: fresh(TtsTextRuleKind.preSynthesis),
  );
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
      // 半途失败：按同一份日志放回，再报错。
      await import.saveJournal();
      await _revert(host, rules, undo, import.journal, force: true);
      if (e is FormatException || e is SyncAssetPackageIncompleteException) {
        Error.throwWithStackTrace(
          MediaPackageException('package_corrupt', '包里的内容不完整：$e'),
          stack,
        );
      }
      rethrow;
    }
    await import.saveJournal();
    await _pruneUndo(host, keep: runId);
    return <String, Object?>{'runId': runId, ...result};
  } catch (_) {
    if (!committed && await undo.exists()) await undo.delete(recursive: true);
    rethrow;
  } finally {
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

/// 一次导入的落库。每一步动手之前先把前态记进 [journal]，撤销与失败回滚用同一份。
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

  Future<void> saveJournal() async {
    final File part = File(p.join(undo.path, 'journal.json.part'));
    await part.writeAsString(jsonEncode(journal), flush: true);
    await part.rename(p.join(undo.path, 'journal.json'));
  }

  Future<void> backUp() async {
    final String? bookKey = plan.bookKey;
    if (bookKey == null) return;
    final FushiDatabase db = host.database;
    final AudiobookIdentityRows? rows = await loadAudiobookIdentityRows(
      db,
      audiobookIdForBook(bookKey),
    );
    final AudiobookRow? row = rows?.audiobooksRow;
    final SrtBookRow? srt = rows?.srtBook;
    if (row == null ||
        srt == null ||
        !await audiobookAudioIsIntact(
          audioPathsJson: row.audioPathsJson,
          audioRoot: rootRegistry.tryResolveNullable(row.audioRoot),
        )) {
      return;
    }
    await SyncAssetPackageService(db: db).exportAudioDatabasePackage(
      srtBookUid: srt.uid,
      outputFile: File(p.join(undo.path, _kPreviousAudio)),
      bookKey: bookKey,
    );
  }

  /// 暂存里的一份 JSON；没有这一份为 null，内容坏了抛 [FormatException]。
  Future<Object?> _read(String name) async {
    final File file = File(p.join(staging.path, name));
    return await file.exists() ? jsonDecode(await file.readAsString()) : null;
  }

  Future<Map<String, Object?>> commit(
    void Function(String bookKey)? onCreated,
  ) async {
    final FushiDatabase db = host.database;
    final Object? castJson = await _read(AudiobookPackagePaths.cast);
    final Object? seriesJson = await _read(AudiobookPackagePaths.series);
    final Object? voicingJson = await _read(AudiobookPackagePaths.voicing);

    final bool created = plan.bookKey == null;
    final String bookKey;
    if (plan.bookKey case final String key) {
      bookKey = key;
      journal['before'] = await captureAudiobookRegistration(db, key);
    } else {
      bookKey = await EpubImporter.importFromPath(
        db: db,
        filePath: _path(AudiobookPackagePaths.epub),
        fileName: '${plan.manifest.title}.epub',
      );
      onCreated?.call(bookKey);
    }
    journal
      ..['bookKey'] = bookKey
      ..['created'] = created;
    await host.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
      bookKey,
    ]);

    // 音频、时间轴、封面与各章清单：整套换过去，失败时旧的一套原样还在。
    await SyncAssetPackageService(db: db).importAudioDatabasePackage(
      packageFile: File(_path(AudiobookPackagePaths.audio)),
      audioDatabaseRoot: await _audiobookRoot(bookKey),
      bookKeyOverride: bookKey,
      stopPlayback: true,
    );
    journal['revision'] = await audiobookRegistrationRevision(db, bookKey);

    final TtsCastStore casts = ttsCastStoreFor(host);
    final CastVoicingStore voicings = ttsVoicingStoreFor(host);
    journal['castBefore'] = await casts.exists(bookKey)
        ? (await casts.load(bookKey)).toJson()
        : null;
    journal['voicingBefore'] = (await voicings.load(bookKey)).toJson();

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

    if (cast == null) {
      await casts.delete(bookKey);
    } else {
      localize(cast.avatars);
      final List<String> used = avatars.usedBy(<CastAvatars>[cast.avatars]);
      journal['avatarFiles'] = used;
      await avatars.install(used);
      await casts.save(bookKey, cast);
    }
    journal['castAfter'] = cast?.toJson();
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
      );
    }

    if (addRules && plan.newRuleCount > 0) {
      journal['rules'] = <String, Object?>{};
      Future<void> add(
        TtsTextRuleKind kind,
        List<TtsPronunciationRule> fresh,
      ) async {
        if (fresh.isEmpty) return;
        (journal['rules']! as Map<String, Object?>)[kind.name] = <Object?>[
          for (final TtsPronunciationRule r in fresh) r.toJson(),
        ];
        await rules.save(kind, <TtsPronunciationRule>[
          ...rules.load(kind),
          ...fresh,
        ]);
      }

      await add(TtsTextRuleKind.pronunciation, plan.newRules.pronunciation);
      await add(TtsTextRuleKind.preSynthesis, plan.newRules.preSynthesis);
    }
    return <String, Object?>{
      'bookKey': bookKey,
      'title': (await db.getEpubBook(bookKey))?.title ?? plan.manifest.title,
      'created': created,
      'replacedAudio': plan.replacesAudio,
      'replacedCast': plan.replacesCast,
      'lines': plan.manifest.lines,
      'rulesAdded': addRules ? plan.newRuleCount : 0,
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

/// 撤销一次导入。[busy] 判本机这本书现在能不能动。
Future<MediaPackageUndoResult> revertAudiobookPackageImport(
  AudioProductionHost host,
  String runId, {
  required TtsTextRulesStore rules,
  required String? Function(String bookKey) busy,
}) async {
  final Directory undo = _undoDir(host, runId);
  final Map<String, Object?>? journal = await _readJournal(undo);
  if (journal == null) {
    return (status: 'superseded', message: '这次导入的撤销记录已不在（已撤销或已清理）');
  }
  final String bookKey = '${journal['bookKey']}';
  if (busy(bookKey) case final String code) {
    return (status: 'failed', message: audiobookPackageBusyMessage(code));
  }
  return _revert(host, rules, undo, journal, force: false);
}

Future<Map<String, Object?>?> _readJournal(Directory undo) async {
  final File file = File(p.join(undo.path, 'journal.json'));
  if (!await file.exists()) return null;
  final Object? raw = jsonDecode(await file.readAsString());
  return raw is Map ? Map<String, Object?>.from(raw) : null;
}

/// 按 [journal] 放回。[force] = 导入自己失败后的回滚：不看之后有没有改过，做到哪步放到哪步。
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
  final Object? rawKey = journal['bookKey'];
  if (rawKey is String) {
    final String bookKey = rawKey;
    final bool castSaved = journal.containsKey('castAfter');
    if (!force) {
      final Object? now = await casts.exists(bookKey)
          ? (await casts.load(bookKey)).toJson()
          : null;
      if (await audiobookRegistrationRevision(db, bookKey) !=
              journal['revision'] ||
          jsonEncode(now) != jsonEncode(journal['castAfter'])) {
        return (status: 'superseded', message: '导入之后这本书的有声书或选角又被改过，没有覆盖');
      }
    }
    await host.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
      bookKey,
    ]);
    final bool created = journal['created'] == true;
    for (final Object? entry
        in (journal['series'] as List<Object?>?) ?? const <Object?>[]) {
      if (entry is! Map) continue;
      await revertPackageSeries(
        host,
        Map<String, Object?>.from(entry),
        keptBooks: const <String>{},
        deletedBooks: <String>{if (created) bookKey},
      );
    }
    if (created) {
      await AudiobookRepository(
        db,
      ).deleteAudiobookIdentity(audiobookIdForBook(bookKey));
      await casts.delete(bookKey);
      await voicings.save(bookKey, CastVoicingLedger());
      final EpubBookRow? row = await db.getEpubBook(bookKey);
      if (row != null) {
        await db.deleteEpubBook(bookKey);
        await deleteEpubImageIndexCache(
          rootRegistry.localPathOrEmpty(row.extractDir),
        );
      }
    } else {
      if (journal.containsKey('revision')) {
        await _restoreAudio(host, undo, bookKey, journal['before']);
      }
      if (castSaved || journal.containsKey('castBefore')) {
        final Object? before = journal['castBefore'];
        before == null
            ? await casts.delete(bookKey)
            : await casts.save(bookKey, TtsCast.fromJson(before));
      }
      if (journal.containsKey('voicingBefore')) {
        await voicings.save(
          bookKey,
          CastVoicingLedger.fromJson(journal['voicingBefore']),
        );
      }
    }
    await deleteUnusedCastAvatars(
      host,
      ((journal['avatarFiles'] as List<Object?>?) ?? const <Object?>[])
          .whereType<String>(),
      await _avatarLayers(host, bookKey),
    );
  }
  final Object? addedRules = journal['rules'];
  if (addedRules is Map) {
    for (final TtsTextRuleKind kind in TtsTextRuleKind.values) {
      final Object? added = addedRules[kind.name];
      if (added is! List) continue;
      final Set<String> gone = <String>{
        for (final Object? r in added) jsonEncode(r),
      };
      await store.save(kind, <TtsPronunciationRule>[
        for (final TtsPronunciationRule r in store.load(kind))
          if (!gone.contains(jsonEncode(r.toJson()))) r,
      ]);
    }
  }
  // 撤销记录与备份只有这一份：撤回的内容先落盘再删。
  await db.flushCommitsToDisk();
  await undo.delete(recursive: true);
  return (status: 'done', message: '已撤销导入');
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
    );
  } else if (snapshot['exists'] == true) {
    // 导入之前音频就已经缺了，没有备份：只放回登记。
    await restoreAudiobookRegistration(db, bookKey, snapshot);
    return;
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
