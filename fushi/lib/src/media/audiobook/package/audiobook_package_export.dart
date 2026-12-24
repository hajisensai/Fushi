/// 有声书包（`.fushi-audiobook`）的导出：正文 + 有声书 + 选角 / 头像 / 系列 / 用到的读法规则。
/// 格式见 `docs/specs/2026-12-24-audiobook-sentence-storage-and-package.md` §3。
///
/// [planAudiobookPackageExport] 当场判能不能导；[runAudiobookPackageExport] 在任务里写文件。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/utils/archive/media_package.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_package.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 有声书包的暂存与撤销根目录。
Directory audiobookPackageRoot(AudioProductionHost host) => Directory(
  AppStorageArea.audiobookPackage.pathUnder(host.databaseDirectory.path),
);

/// [bookKey] 现在为什么不能导出 / 被导入替换 / 撤销：`busy`（制作在排队或在跑）、
/// `import_running` / `export_running`（别的包任务占着它）；null = 可以。[except] = 导入任务
/// 复查时不把自己算进去。
String? audiobookPackageBusy(
  String bookKey, {
  required TtsRenderQueue renderQueue,
  required MangaAudioPackageTasks packages,
  MangaAudioPackageTask? except,
}) {
  final TtsRenderJob? job = renderQueue.latestFor(bookKey);
  if (job != null && !job.isTerminal) return 'busy';
  if (ttsCastAiEditing(bookKey)) return 'busy';
  final MangaAudioPackageTask? task = packages.claimingVolume(
    bookKey,
    except: except,
  );
  if (task == null) return null;
  return task.kind == MangaAudioPackageTaskKind.import
      ? 'import_running'
      : 'export_running';
}

/// 占用原因的说明（控制通道与日志用；界面按原因码取本地化文案）。
String audiobookPackageBusyMessage(String code) => switch (code) {
  'import_running' => '这本书正在导入有声书包，等它结束',
  'export_running' => '这本书正在导出有声书包，等它结束',
  _ => '这本书正在制作有声书或标注说话人，等它结束或先取消',
};

/// 判定时就读好的导出内容。
class AudiobookPackageExportPlan {
  const AudiobookPackageExportPlan._({
    required this.book,
    required this.srtBookUid,
  });

  final EpubBookRow book;
  final String srtBookUid;

  String get bookKey => book.bookKey;
}

/// 默认文件名。
String audiobookPackageFileName(String title) =>
    '${safeWindowsFileName(title.trim().isEmpty ? 'audiobook' : title.trim())}'
    '$kAudiobookPackageExtension';

/// 能不能导出 [bookKey]。不能时抛 [MediaPackageException]：`not_found` / `not_epub` /
/// `no_audio` / `missing_audio` / [busy] 给的原因码。
Future<AudiobookPackageExportPlan> planAudiobookPackageExport(
  AudioProductionHost host,
  String bookKey, {
  required String? Function(String bookKey) busy,
}) async {
  final FushiDatabase db = host.database;
  final EpubBookRow? book = await db.getEpubBook(bookKey);
  if (book == null) {
    throw MediaPackageException('not_found', '书架里没有这本书：$bookKey');
  }
  if (BookFormat.parseOrEpub(book.format) != BookFormat.epub) {
    throw MediaPackageException('not_epub', '「${book.title}」不是 EPUB 书');
  }
  final Audiobook? audiobook = await AudiobookRepository(
    db,
  ).registrationForBook(bookKey);
  final SrtBookRow? srtBook = (await loadAudiobookIdentityRows(
    db,
    audiobookIdForBook(bookKey),
  ))?.srtBook;
  if (audiobook == null || srtBook == null) {
    throw MediaPackageException('no_audio', '「${book.title}」还没有有声书');
  }
  final List<String> audio = audiobook.audioPaths ?? const <String>[];
  if (audio.isEmpty || !audio.every((String f) => File(f).existsSync())) {
    throw MediaPackageException('missing_audio', '「${book.title}」有音频文件缺失');
  }
  if (busy(bookKey) case final String code) {
    throw MediaPackageException(code, audiobookPackageBusyMessage(code));
  }
  return AudiobookPackageExportPlan._(book: book, srtBookUid: srtBook.uid);
}

/// 在任务表里起一个导出。[resultOf] 改写任务结果（控制通道换成条目键）。目标文件或这本书已被
/// 占用时同步抛 [MediaPackageException]。
MangaAudioPackageTask startAudiobookPackageExport(
  AudioProductionHost host,
  AudiobookPackageExportPlan plan, {
  required MangaAudioPackageTasks tasks,
  required TtsTextRulesStore rules,
  required List<TtsVoicePreset> voices,
  required String outputPath,
  required String appLabel,
  Map<String, Object?> Function(Map<String, Object?> result)? resultOf,
}) => tasks.start(
  kind: MangaAudioPackageTaskKind.export,
  path: outputPath,
  claims: <String>{mangaPackageBookClaim(plan.bookKey)},
  run: (MangaAudioPackageTask task) async {
    final Map<String, Object?> result = await runAudiobookPackageExport(
      host,
      plan,
      rules: rules,
      runId: task.id.value,
      outputPath: outputPath,
      appLabel: appLabel,
      voiceNames: <String, String>{
        for (final TtsVoicePreset v in voices) v.id: v.name,
      },
      onProgress: task.report,
      cancel: task.cancelToken,
    );
    return resultOf?.call(result) ?? result;
  },
);

class _ManifestWriter implements MediaPackageManifestWriter {
  const _ManifestWriter(this.template);

  final AudiobookPackageManifest template;

  @override
  String get name => AudiobookPackagePaths.manifest;

  @override
  Uint8List encode(Map<String, MediaPackageFiles> groups) => utf8.encode(
    template
        .withFiles(
          groups[AudiobookPackagePaths.book] ?? MediaPackageFiles.empty,
        )
        .encode(),
  );
}

/// 写包。取消抛 [MediaPackageCancelled]，半成品都已删掉。[voiceNames] 是本机声音 id → 名字。
Future<Map<String, Object?>> runAudiobookPackageExport(
  AudioProductionHost host,
  AudiobookPackageExportPlan plan, {
  required TtsTextRulesStore rules,
  required String runId,
  required String outputPath,
  required String appLabel,
  Map<String, String> voiceNames = const <String, String>{},
  void Function(String phase, double? progress)? onProgress,
  MediaPackageCancelToken? cancel,
}) async {
  final FushiDatabase db = host.database;
  final String bookKey = plan.bookKey;
  final Directory staging = Directory(
    p.join(audiobookPackageRoot(host).path, '.export-$runId'),
  );
  try {
    onProgress?.call('collecting', null);
    await staging.create(recursive: true);
    final String extractDir = rootRegistry.localPathOrEmpty(
      plan.book.extractDir,
    );
    final File epub = File(p.join(staging.path, 'book.epub'));
    final CastAvatarOrigin? origin = await castAvatarOriginOf(host, bookKey);
    final String? content = origin?.content;
    if (content == null ||
        !await repackageExtractedEpub(extractDir, epub.path)) {
      throw MediaPackageException(
        'missing_book',
        '「${plan.book.title}」的正文文件读不出来',
      );
    }
    cancel?.throwIfCancelled();
    final File audio = File(p.join(staging.path, 'audio.fushiaudio'));
    await SyncAssetPackageService(db: db).exportAudioDatabasePackage(
      srtBookUid: plan.srtBookUid,
      outputFile: audio,
      bookKey: bookKey,
      relativePaths: true,
    );
    cancel?.throwIfCancelled();

    final TtsCastStore castStore = ttsCastStoreFor(host);
    final bool hasCast = await castStore.exists(bookKey);
    final TtsCast cast = await castStore.load(bookKey);
    final CastVoicingLedger voicing = await ttsVoicingStoreFor(
      host,
    ).load(bookKey);
    final String? seriesKey = await resolveSeriesKey(host, bookKey);
    final SeriesCastProfile? series = seriesKey == null
        ? null
        : await seriesCastStoreFor(host).load(seriesKey);
    final TtsExistingAudiobook existing = await readTtsStudioExistingAudiobook(
      db,
      bookKey,
    );
    final List<AudioCueRow> cues = await db.getCuesForBook(bookKey);
    final ({
      List<TtsPronunciationRule> pronunciation,
      List<TtsPronunciationRule> preSynthesis,
    })
    used = existing.isGenerated
        ? ttsRulesUsedBy(
            cues.map((AudioCueRow c) => c.cueText),
            pronunciation: rules.load(TtsTextRuleKind.pronunciation),
            preSynthesis: rules.load(TtsTextRuleKind.preSynthesis),
          )
        : (
            pronunciation: const <TtsPronunciationRule>[],
            preSynthesis: const <TtsPronunciationRule>[],
          );
    final Set<String> voices = <String>{
      for (final TtsStoredChapter c in existing.chapters) ?c.manifest.presetId,
      if (existing.isGenerated || hasCast)
        ...ttsStudioRenderVoiceIds(
          defaultPresetId: null,
          cast: cast,
          series: series,
        ),
    };
    final CastAvatarExport avatars = await planCastAvatarExport(
      host,
      <CastAvatars>[cast.avatars, ?series?.voices.avatars],
      volumeIds: <String, String>{bookKey: AudiobookPackagePaths.volumeId},
    );
    final AudiobookPackageManifest manifest = AudiobookPackageManifest(
      createdAt: DateTime.now().millisecondsSinceEpoch,
      app: appLabel,
      title: plan.book.title,
      epubTitle:
          (await loadEpubForStudio(db, bookKey))?.book.title ?? plan.book.title,
      author: plan.book.author,
      content: content,
      generated: existing.isGenerated,
      chapters: existing.chapters.length,
      lines: cues.length,
      voices: <AudiobookPackageVoice>[
        for (final String id in voices) (id: id, name: voiceNames[id] ?? id),
      ],
      seriesTitle: seriesKey == null
          ? null
          : await _seriesTitle(db, seriesKey, series!),
      seriesVolumes: <CastAvatarOrigin>[
        if (seriesKey != null)
          for (final String key in await seriesMemberBooks(host, seriesKey))
            if (key == bookKey)
              origin!
            else
              ?await castAvatarOriginOf(host, key),
      ],
      files: MediaPackageFiles.empty,
    );
    cancel?.throwIfCancelled();

    final List<MediaPackageZipEntry> entries = <MediaPackageZipEntry>[
      for (final MapEntry<String, String> f in avatars.files.entries)
        MediaPackageZipEntry.file(f.key, f.value),
      if (hasCast)
        _json(
          AudiobookPackagePaths.cast,
          cast.toJson()
            ..['avatars'] = castAvatarsToJson(avatars.pack(cast.avatars)),
        ),
      if (series != null)
        _json(AudiobookPackagePaths.series, _seriesJson(series, avatars)),
      if (!voicing.isEmpty)
        _json(AudiobookPackagePaths.voicing, voicing.toJson()),
      if (used.pronunciation.isNotEmpty || used.preSynthesis.isNotEmpty)
        _json(AudiobookPackagePaths.rules, <String, Object?>{
          TtsTextRuleKind.pronunciation.name: <Object?>[
            for (final TtsPronunciationRule r in used.pronunciation) r.toJson(),
          ],
          TtsTextRuleKind.preSynthesis.name: <Object?>[
            for (final TtsPronunciationRule r in used.preSynthesis) r.toJson(),
          ],
        }),
      MediaPackageZipEntry.file(
        AudiobookPackagePaths.epub,
        epub.path,
        group: AudiobookPackagePaths.book,
      ),
      MediaPackageZipEntry.file(
        AudiobookPackagePaths.audio,
        audio.path,
        group: AudiobookPackagePaths.book,
      ),
    ];
    final int total = await epub.length() + await audio.length();
    int done = 0;
    onProgress?.call('writing', 0);
    await File(outputPath).parent.create(recursive: true);
    await writeMediaPackageZip(
      outputPath: outputPath,
      entries: entries,
      manifest: _ManifestWriter(manifest),
      cancel: cancel,
      onBytes: (int delta) {
        done += delta;
        onProgress?.call('writing', (done / total).clamp(0.0, 1.0));
      },
    );
    return <String, Object?>{
      'path': outputPath,
      'bytes': await File(outputPath).length(),
      'bookKey': bookKey,
      'title': plan.book.title,
      'generated': manifest.generated,
      'lines': manifest.lines,
      'avatars': avatars.files.length,
    };
  } finally {
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

MediaPackageZipEntry _json(String name, Object? value) =>
    MediaPackageZipEntry.bytes(name, utf8.encode(jsonEncode(value)));

/// 系列档案的包内写法：头像换成包内记录；成员是源设备的 bookKey，不进包（先后在清单里）。
Map<String, Object?> _seriesJson(
  SeriesCastProfile series,
  CastAvatarExport avatars,
) {
  final SeriesCastProfile copy = SeriesCastProfile.fromJson(
    jsonDecode(jsonEncode(series.toJson())),
  )!;
  final CastAvatars packed = avatars.pack(series.voices.avatars);
  copy.members.clear();
  copy.voices.avatars
    ..clear()
    ..addAll(packed);
  return copy.toJson();
}

Future<String> _seriesTitle(
  FushiDatabase db,
  String seriesKey,
  SeriesCastProfile series,
) async {
  if (series.title.trim().isNotEmpty) return series.title.trim();
  final int? collection = seriesCollectionId(seriesKey);
  return collection == null
      ? ''
      : (await db.getMediaCollectionById(collection))?.name ?? '';
}
