/// 丢弃卷更新时退下来的旧台词与声音（BUG-6339）。只有用户在演出稿页明确点了才走到这里：
/// 换页、重新标注、重新生成、导入别人的包都不删它们。
library;

import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

/// 去掉 [page] 与它的声音。卷的页号还没换完时抛 [MangaAudioScriptRelocatedException]：这时
/// 删掉的会被换好的那一份盖回来。
Future<void> discardMangaRetiredPage(
  AudioProductionHost host,
  String bookKey,
  MangaRetiredPage page,
) => mangaAudioWriteGate.run(bookKey, () async {
  if (MangaAudioPageUpdates.holdsScript(bookKey)) {
    throw MangaAudioScriptRelocatedException(bookKey);
  }
  await mangaRetiredStoreFor(host).discard(bookKey, page.key);
});
