/// 漫画有声成品入库：把生成端写好的 [MangaRenderManifest] 登记成 `Audiobooks` +
/// `AudioCues`（设计 §3），以及单句补回后的增量更新。
///
/// 库里的形态（生成端与播放端的契约，见 `manga_audio_render.dart` 文件头）：
/// - `Audiobooks.alignmentFormat` = [kMangaAlignmentFormat]，`alignmentPath` = 清单
///   路径，音频列表 = 清单里各句的文件（按行顺序；落库成绝对路径——仓库层
///   `AudiobookRepository.replaceAudio` 的契约是落地后的绝对路径，播放 / 删除 / 数据
///   根迁移都按它读）；
/// - 每句一条 cue：`chapterHref` = [mangaPageHref]，`textFragmentId` =
///   [mangaBlocksFragment]，`startMs = 0`、`endMs = 时长`、`audioFileIndex` =
///   `sentenceIndex` = 行下标。逐句生成即有精确时间，不跑匹配器。
///
/// 页停留 / `lead` / 句间停顿不进库（它们不是句），播放时由
/// `manga_audio_playback_plan.dart` 按清单的时间表插入。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

import 'package:crypto/crypto.dart' show sha1;
import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart'
    show MokuroPayload;
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart'
    show mangaPayloadOcrSignature;
import 'package:path/path.dart' as p;

export 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart'
    show mangaAudioCues, mangaAudioLinePath;

/// 一本漫画已登记的有声成品。
class MangaAudioRegistration {
  const MangaAudioRegistration({
    required this.bookKey,
    required this.manifestFile,
    required this.manifest,
  });

  final String bookKey;
  final File manifestFile;
  final MangaRenderManifest manifest;

  String get manifestDir => manifestFile.parent.path;

  /// 第 [lineIndex] 句音频的绝对路径。
  String linePath(MangaRenderedLine line) =>
      mangaAudioLinePath(manifestFile, line);
}

/// 登记（或整份替换）[bookKey] 的漫画有声成品。幂等：同一份清单重复登记得到同样的
/// 行；换了清单则音频列表、对齐与 cue 整组换掉。进度按仓库层既有规则处理：音频列表
/// 真变了且断点所在文件之前变了才归零，cue 时长变了按旧 / 新 cue 换算
/// （`AudiobookRepository.replaceAudio` / `saveCues`）。
///
/// 清单还是没跟上换页的旧内容（[MangaAudioPageUpdates.isOutdatedExternal]）时抛
/// [StateError]、什么都不写：入口先用 [checkMangaAudioManifest] 校验，给用户说明原因。
Future<void> registerMangaAudio(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
  required MangaRenderManifest manifest,
}) => db.transaction(() async {
  final StoredPath stored = rootRegistry.toStored(manifestFile.absolute.path);
  if (MangaAudioPageUpdates.isOutdatedExternal(bookKey, stored, manifest)) {
    throw StateError(kMangaAudioExternalOwed);
  }
  final AudiobookRepository repo = AudiobookRepository(db);
  await repo.ensureAudiobook(bookKey);
  await repo.replaceAlignment(
    bookKey: bookKey,
    format: kMangaAlignmentFormat,
    path: stored,
  );
  await repo.replaceAudio(
    bookKey: bookKey,
    audioPaths: <String>[
      for (final MangaRenderedLine line in manifest.lines)
        mangaAudioLinePath(manifestFile.absolute, line),
    ],
  );
  await repo.saveCues(
    bookKey: bookKey,
    cues: mangaAudioCues(bookKey, manifest),
  );
  await MangaAudioPageUpdates.externalRegistered(bookKey, stored);
});

/// 登记着的外部清单还没跟上卷的页号（它所在的盘没接上、或目录写不进去，BUG-6339）：里面的
/// 页号都是旧版本的，不能播、不能按句改、不能导出。接回来补上、重新导入或重新生成之后恢复。
Future<bool> mangaExternalAudioOwed(FushiDatabase db, String bookKey) async =>
    MangaAudioPageUpdates.owesExternal(
      bookKey,
      (await db.getAudiobookByBookKey(bookKey))?.alignmentPath,
    );

/// [mangaExternalAudioOwed] 时的失败码。
const String kMangaAudioExternalOwed = 'manga_external_pages';

/// 单句补回之后更新库：生成端已用 [MangaRenderManifest.replaceLine] 换好这一句并
/// 存回清单，这里只把这一句的音频路径、时长与文本写进库，其余句子原样不动。
///
/// 库里的 cue 与清单行数对不上（库是旧清单登记的）时退回整份重登记——那不是「一句
/// 的变化」。[lineId] 不在清单里返回 false。
Future<bool> updateMangaAudioLine(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
  required MangaRenderManifest manifest,
  required String lineId,
}) => updateMangaAudioLines(
  db,
  bookKey: bookKey,
  manifestFile: manifestFile,
  manifest: manifest,
  lineIds: <String>[lineId],
);

/// 多句一起换过之后更新库（批量补回 / 换本地音频 / 按角色重生成 / 它们的撤销）：只把
/// [lineIds] 这几句的音频路径、时长与文本写进库，一个事务写完；续听位置仍在同一句
/// （`AudiobookRepository.swapAudioFiles`：落在被换的句子里就从它开头接着听，别的
/// 句子里原样保留偏移）。规则同 [updateMangaAudioLine]：库与
/// 清单行数对不上时整份重登记；[lineIds] 里有不在清单里的句子返回 false（什么都不写）。
Future<bool> updateMangaAudioLines(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
  required MangaRenderManifest manifest,
  required Iterable<String> lineIds,
}) async {
  final Set<int> indexes = <int>{};
  for (final String lineId in lineIds) {
    final int index = manifest.lines.indexWhere(
      (MangaRenderedLine l) => l.lineId == lineId,
    );
    if (index < 0) return false;
    indexes.add(index);
  }
  if (indexes.isEmpty) return true;
  final AudiobookRepository repo = AudiobookRepository(db);
  final List<AudioCue> stored = await repo.cuesForBook(bookKey);
  final Audiobook? audiobook = await repo.registrationForBook(bookKey);
  final List<String>? paths = audiobook?.audioPaths;
  if (audiobook == null ||
      audiobook.alignmentFormat != kMangaAlignmentFormat ||
      paths == null ||
      paths.length != manifest.lines.length ||
      stored.length != manifest.lines.length) {
    await registerMangaAudio(
      db,
      bookKey: bookKey,
      manifestFile: manifestFile,
      manifest: manifest,
    );
    return true;
  }
  stored.sort((AudioCue a, AudioCue b) => a.audioFileIndex - b.audioFileIndex);
  final List<String> nextPaths = List<String>.of(paths);
  for (final int index in indexes) {
    nextPaths[index] = mangaAudioLinePath(
      manifestFile.absolute,
      manifest.lines[index],
    );
  }
  final List<AudioCue> nextCues = <AudioCue>[
    for (int i = 0; i < stored.length; i++)
      indexes.contains(i)
          ? mangaAudioCue(bookKey, manifest.lines[i], i)
          : stored[i],
  ];
  // 句子结构没变、只换了这几句的音频：cue、音频列表与续听位置一起改，断点仍在同一句
  // （落在被换的句子里就从它开头接着听），不按「换了一套音频」归零。
  await repo.swapAudioFiles(
    bookKey: bookKey,
    cues: nextCues,
    paths: <int, String>{
      for (final int index in indexes) index: nextPaths[index],
    },
  );
  return true;
}

/// [bookKey] 登记过的漫画有声成品；没有、不是漫画格式、清单读不出来都返回 null。卷就地
/// 更新后清单还没换到新页号（上次中断、外部清单所在的盘刚接回来）时先补做完；补不上也是
/// null——旧页号的清单不能拿来播（BUG-6339）。
Future<MangaAudioRegistration?> loadMangaAudio(
  FushiDatabase db,
  String bookKey,
) async {
  final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
  if (row == null || row.alignmentFormat != kMangaAlignmentFormat) return null;
  if (!await MangaAudioPageUpdates.settle(db, bookKey) ||
      MangaAudioPageUpdates.owesExternal(bookKey, row.alignmentPath)) {
    return null;
  }
  final File manifestFile = File(
    rootRegistry.localPathOrEmpty(row.alignmentPath),
  );
  final MangaRenderManifest? manifest = await MangaRenderManifest.load(
    manifestFile,
  );
  // 一句都没有 = 换页后全卷都待重标：没有可播放的，不起一个空会话。
  if (manifest == null || manifest.lines.isEmpty) return null;
  return MangaAudioRegistration(
    bookKey: bookKey,
    manifestFile: manifestFile,
    manifest: manifest,
  );
}

/// 手动导入一份清单的结果。
enum MangaAudioImportResult {
  imported,

  /// 读不出 / 结构坏的清单。
  invalid,

  /// 清单页数与这一卷的 `manga.json` 不符（不是这卷的成品）。
  pageMismatch,

  /// 清单引用的音频文件缺失。
  missingAudio,

  /// 清单记的 OCR 签名与本卷当前 OCR 不符（OCR 重跑过：块下标对不上，高亮会错位）。
  ocrMismatch,

  /// 清单还是卷换页之前的旧内容，页号对不上现在的卷，又没法就地改（BUG-6339）。
  pagesOutdated,
}

/// 清单是不是这一卷当前 OCR 的成品：页数不符 → [MangaAudioImportResult.pageMismatch]；
/// 清单记了 OCR 签名而与本卷当前签名（与标注 / 生成同一种：引擎签名优先，mokuro 导入
/// 的卷按块内容算）不符 → [MangaAudioImportResult.ocrMismatch]；对得上返回 null。
MangaAudioImportResult? mangaManifestVolumeMismatch(
  MangaRenderManifest manifest,
  MokuroPayload payload,
) {
  if (payload.images.length != manifest.pageCount) {
    return MangaAudioImportResult.pageMismatch;
  }
  final String? recorded = manifest.engineSignature;
  if (recorded != null && recorded != mangaPayloadOcrSignature(payload)) {
    return MangaAudioImportResult.ocrMismatch;
  }
  return null;
}

/// 一份成品清单对某一卷的校验结论（界面「导入有声漫画」与控制通道 `tts import` 共用）。
class MangaAudioManifestCheck {
  const MangaAudioManifestCheck._({
    this.failure,
    this.manifest,
    this.volumePages,
    this.missingFiles = const <String>[],
  });

  /// 没通过的原因；null = 可以登记。
  final MangaAudioImportResult? failure;

  /// 读出的清单（[MangaAudioImportResult.invalid] 时为 null）。
  final MangaRenderManifest? manifest;

  /// 本卷 `manga.json` 的页数（读不出本卷时为 null）。
  final int? volumePages;

  /// 清单引用而磁盘上不存在的音频（绝对路径，按清单顺序）。
  final List<String> missingFiles;

  bool get ok => failure == null;
}

/// 校验清单：结构、页数与 OCR 签名与本卷一致、引用的音频都在。不写库。
Future<MangaAudioManifestCheck> checkMangaAudioManifest(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
}) async {
  final MangaRenderManifest? manifest = await MangaRenderManifest.load(
    manifestFile,
  );
  if (manifest == null) {
    return const MangaAudioManifestCheck._(
      failure: MangaAudioImportResult.invalid,
    );
  }
  if (MangaAudioPageUpdates.isOutdatedExternal(
    bookKey,
    rootRegistry.toStored(manifestFile.absolute.path),
    manifest,
  )) {
    return MangaAudioManifestCheck._(
      failure: MangaAudioImportResult.pagesOutdated,
      manifest: manifest,
    );
  }
  int? volumePages;
  final EpubBookRow? row = await db.getEpubBook(bookKey);
  if (row != null) {
    final File mangaJson = File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath),
    );
    if (await mangaJson.exists()) {
      MokuroPayload? payload;
      try {
        payload = await readMangaJsonInBackground(mangaJson.path);
      } on Object {
        // 读不出本卷的 manga.json：不拿它否决导入，播放时阅读器还会再核一次页数。
      }
      if (payload != null) {
        volumePages = payload.images.length;
        final MangaAudioImportResult? mismatch = mangaManifestVolumeMismatch(
          manifest,
          payload,
        );
        if (mismatch != null) {
          return MangaAudioManifestCheck._(
            failure: mismatch,
            manifest: manifest,
            volumePages: volumePages,
          );
        }
      }
    }
  }
  final List<String> missing = <String>[
    for (final MangaRenderedLine line in manifest.lines)
      if (!await File(mangaAudioLinePath(manifestFile, line)).exists())
        mangaAudioLinePath(manifestFile, line),
  ];
  return MangaAudioManifestCheck._(
    failure: missing.isEmpty ? null : MangaAudioImportResult.missingAudio,
    manifest: manifest,
    volumePages: volumePages,
    missingFiles: missing,
  );
}

/// 漫画卡「导入有声漫画」：校验清单（[checkMangaAudioManifest]）后登记。
/// 生成端（制作台）直接调 [registerMangaAudio]，不走这里。
Future<MangaAudioImportResult> importMangaAudioManifest(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
}) async {
  await settleMangaAudioImport(
    db,
    bookKey: bookKey,
    manifestFile: manifestFile,
  );
  return mangaAudioWriteGate.run(
    bookKey,
    () => _importMangaAudioManifest(db, bookKey, manifestFile),
  );
}

/// 校验 [manifestFile] 之前：它欠着的换页先就地补上（[MangaAudioPageUpdates.settleForImport]）。
/// 导入入口（界面与控制通道）都先走这里，在拿这一卷的读写闸之前。
Future<void> settleMangaAudioImport(
  FushiDatabase db, {
  required String bookKey,
  required File manifestFile,
}) => MangaAudioPageUpdates.settleForImport(
  db,
  bookKey,
  rootRegistry.toStored(manifestFile.absolute.path),
);

Future<MangaAudioImportResult> _importMangaAudioManifest(
  FushiDatabase db,
  String bookKey,
  File manifestFile,
) async {
  // 上一份登记的页号还没对完就换登记，补做时会按旧的那份写回来。
  if (MangaAudioPageUpdates.isBlocked(bookKey)) {
    throw MangaAudioVolumeBusyException(bookKey, kMangaAudioPagesUpdating);
  }
  final MangaAudioManifestCheck check = await checkMangaAudioManifest(
    db,
    bookKey: bookKey,
    manifestFile: manifestFile,
  );
  if (check.failure case final MangaAudioImportResult failure) return failure;
  await registerMangaAudio(
    db,
    bookKey: bookKey,
    manifestFile: manifestFile,
    manifest: check.manifest!,
  );
  return MangaAudioImportResult.imported;
}

/// [row] 是不是一份真的登记（`ensureAudiobookRow` 建出的空行不算）。
bool audiobookRowHasRegistration(AudiobookRow row) =>
    rootRegistry.localPathOrEmpty(row.alignmentPath).isNotEmpty ||
    row.audioRoot != null ||
    (row.audioPathsJson?.isNotEmpty ?? false);

/// [bookKey] 当前有声登记的指纹（对齐格式 / 路径、音频列表、整组 cue）；没有行为 null。
/// 导入的撤销据此判断导入之后有没有被别的操作（重新生成、单句补回、再导入）改过。
Future<String?> audiobookRegistrationRevision(
  FushiDatabase db,
  String bookKey,
) async {
  final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
  if (row == null) return null;
  final List<AudioCueRow> cues = await db.getCuesForBook(bookKey);
  final String canonical = jsonEncode(<Object?>[
    row.alignmentFormat,
    // 指纹取库内文本：与本机挂载位置无关，数据根迁移前后不变。
    row.alignmentPath?.encode(),
    row.audioRoot?.encode(),
    StoredPathListConverter.toJsonValues(
      row.audioPathsJson ?? const <StoredPath>[],
    ),
    for (final AudioCueRow c in cues)
      <Object?>[
        c.chapterHref,
        c.sentenceIndex,
        c.textFragmentId,
        c.cueText,
        c.startMs,
        c.endMs,
        c.audioFileIndex,
        c.tokenTimingJson,
      ],
  ]);
  return sha1.convert(utf8.encode(canonical)).toString();
}

/// 导入会改的那部分登记的前态快照（可 JSON 往返，撤销载荷持久化进本机操作记录）：
/// audiobooks 行的音频 / 对齐四列、整组 cue、播放断点。没有登记时 `exists` = false。
///
/// 路径列存库里的逻辑路径文本（`storedAudioRoot` / `storedAudioPaths` /
/// `storedAlignmentPath`），撤销原样写回，不经本机路径绕一圈（本机解析不了的值照样放回，
/// BUG-5812 同类）。v182 写进操作记录的旧载荷存的是本机路径（`audioRoot` /
/// `audioPathsJson` / `alignmentPath`），[restoreAudiobookRegistration] 按写入边界换算读回。
Future<Map<String, Object?>> captureAudiobookRegistration(
  FushiDatabase db,
  String bookKey,
) async {
  final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
  final int positionMs = await AudiobookRepository(db).readPositionMs(bookKey);
  if (row == null) {
    return <String, Object?>{'exists': false, 'positionMs': positionMs};
  }
  return <String, Object?>{
    'exists': true,
    'storedAudioRoot': row.audioRoot?.encode(),
    'storedAudioPaths': StoredPathListConverter.toJsonValues(
      row.audioPathsJson ?? const <StoredPath>[],
    ),
    'storedAudioPathsNull': row.audioPathsJson == null,
    'alignmentFormat': row.alignmentFormat,
    'storedAlignmentPath': row.alignmentPath?.encode(),
    'cues': <Map<String, Object?>>[
      for (final AudioCueRow c in await db.getCuesForBook(bookKey))
        <String, Object?>{
          'chapterHref': c.chapterHref,
          'sentenceIndex': c.sentenceIndex,
          'textFragmentId': c.textFragmentId,
          'cueText': c.cueText,
          'startMs': c.startMs,
          'endMs': c.endMs,
          'audioFileIndex': c.audioFileIndex,
          'tokenTimingJson': c.tokenTimingJson,
        },
    ],
    'positionMs': positionMs,
  };
}

/// 快照里的一条路径：新载荷读逻辑路径文本 [storedKey]，v182 旧载荷读本机路径 [legacyKey]
/// 经写入边界换算。
StoredPath? _snapshotPath(
  Map<String, Object?> snapshot,
  String storedKey,
  String legacyKey,
) {
  if (snapshot.containsKey(storedKey)) {
    final Object? stored = snapshot[storedKey];
    return stored is String ? StoredPath.parse(stored) : null;
  }
  return rootRegistry.toStoredNullable(snapshot[legacyKey] as String?);
}

/// 快照里的音频清单（同 [_snapshotPath]：v182 旧载荷 `audioPathsJson` 是本机路径的 JSON）。
List<StoredPathElement>? _snapshotAudioPaths(Map<String, Object?> snapshot) {
  if (snapshot.containsKey('storedAudioPaths')) {
    if (snapshot['storedAudioPathsNull'] == true) return null;
    return StoredPathListConverter.fromJsonValues(
      snapshot['storedAudioPaths']! as List<Object?>,
    );
  }
  final String? legacy = snapshot['audioPathsJson'] as String?;
  if (legacy == null || legacy.isEmpty) return null;
  return rootRegistry.toStoredAll(
    (jsonDecode(legacy) as List<Object?>).cast<String>(),
  );
}

/// 把 [bookKey] 的登记放回 [snapshot]（[captureAudiobookRegistration] 抓的前态）。
/// 只动登记行与 cue，不删任何音频文件；前态没有登记时删掉登记行。
Future<void> restoreAudiobookRegistration(
  FushiDatabase db,
  String bookKey,
  Map<String, Object?> snapshot,
) async {
  final AudiobookRepository repo = AudiobookRepository(db);
  if (snapshot['exists'] != true) {
    await db.deleteAudiobookByBookKey(bookKey);
  } else {
    final Object? rawCues = snapshot['cues'];
    final List<AudioCuesCompanion> cues = <AudioCuesCompanion>[
      if (rawCues is List)
        for (final Object? c in rawCues)
          if (c is Map)
            AudioCuesCompanion.insert(
              bookKey: bookKey,
              chapterHref: '${c['chapterHref']}',
              sentenceIndex: (c['sentenceIndex']! as num).toInt(),
              textFragmentId: '${c['textFragmentId']}',
              cueText: '${c['cueText']}',
              startMs: (c['startMs']! as num).toInt(),
              endMs: (c['endMs']! as num).toInt(),
              audioFileIndex: (c['audioFileIndex']! as num).toInt(),
              tokenTimingJson: Value<String?>(c['tokenTimingJson'] as String?),
            ),
    ];
    await db.transaction(() async {
      await db.ensureAudiobookRow(bookKey);
      await db.patchAudiobook(
        bookKey,
        AudiobooksCompanion(
          audioRoot: Value<StoredPath?>(
            _snapshotPath(snapshot, 'storedAudioRoot', 'audioRoot'),
          ),
          audioPathsJson: Value<List<StoredPathElement>?>(
            _snapshotAudioPaths(snapshot),
          ),
          alignmentFormat: Value<String>('${snapshot['alignmentFormat']}'),
          alignmentPath: Value<StoredPath?>(
            _snapshotPath(snapshot, 'storedAlignmentPath', 'alignmentPath'),
          ),
        ),
      );
      await db.replaceCuesForBook(bookKey, cues);
    });
  }
  final Object? position = snapshot['positionMs'];
  await repo.updatePositionMs(
    bookKey: bookKey,
    positionMs: position is num ? position.toInt() : 0,
  );
}
