/// 丢弃卷更新时退下来的旧台词与声音（BUG-6339）。只有用户在演出稿页明确点了才走到这里：
/// 换页、重新标注、重新生成都不删它们。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show AudiobookRow, rootRegistry;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

/// 从演出稿与这一卷的每份成品清单里去掉 [page]（[MangaRetiredPage.key]），连同它的音频。
/// 演出稿最后写：中途失败时那一页还列在界面上，再点一次接着做完。卷正忙（页号还没换完）
/// 时存盘抛 [MangaAudioScriptRelocatedException]。
Future<void> discardMangaRetiredPage(
  AudioProductionHost host,
  String bookKey,
  MangaRetiredPage page,
) => mangaAudioWriteGate.run(bookKey, () async {
  final AudiobookRow? row = await host.database.getAudiobookByBookKey(bookKey);
  final String registered = row?.alignmentFormat == kMangaAlignmentFormat
      ? rootRegistry.localPathOrEmpty(row?.alignmentPath)
      : '';
  final Set<String> manifests = <String>{
    p.normalize(mangaRenderManifestFile(host, bookKey).absolute.path),
    p.normalize(mangaDramaManifestFile(host, bookKey).absolute.path),
    if (registered.isNotEmpty) p.normalize(File(registered).absolute.path),
  };
  for (final String path in manifests) {
    final File file = File(path);
    final MangaRenderManifest? manifest = await MangaRenderManifest.load(file);
    if (manifest == null) continue;
    final List<MangaRetiredAudio> gone = <MangaRetiredAudio>[
      for (final MangaRetiredAudio a in manifest.retired)
        if (a.key == page.key) a,
    ];
    if (gone.isEmpty) continue;
    manifest.retired.removeWhere((MangaRetiredAudio a) => a.key == page.key);
    await manifest.save(file);
    for (final MangaRetiredAudio a in gone) {
      // 只删换页时挪进退下目录的那些；外部清单里用户自己起名的文件不归 app 删。
      if (p.posix.split(a.file).first != kMangaRetiredAudioDirName) continue;
      final File audio = File(p.join(file.parent.path, a.file));
      if (await audio.exists()) await audio.delete();
    }
  }
  final MangaAudioScriptStore scripts = mangaAudioScriptStoreFor(host);
  final MangaAudioScript script = await scripts.load(bookKey);
  script.retired.removeWhere((MangaRetiredPage r) => r.key == page.key);
  await scripts.save(bookKey, script);
});
