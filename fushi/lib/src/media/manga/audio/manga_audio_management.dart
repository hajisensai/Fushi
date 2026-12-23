/// 卷级解绑和清理是两个独立操作，清理绝不代替解绑。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show audiobookIdForBook;
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart'
    show stopMangaVolumePlayback;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show kMangaAlignmentFormat;
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show ttsVoicingStoreFor;
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

enum MangaAudioAction { unlink, cleanUnlinkedFiles }

/// 清理成品时这一卷还登记着（先解绑才能清）：确认框开着期间有新的登记进来就会撞上。
class MangaAudioStillRegisteredException implements Exception {
  const MangaAudioStillRegisteredException(this.bookKey);

  final String bookKey;

  @override
  String toString() =>
      'MangaAudioStillRegisteredException($bookKey): unlink the volume first';
}

/// 仅由本地卷键派生，不接受清单或外部导入传来的路径。
Iterable<Directory> _products(AudioProductionHost host, String key) sync* {
  yield mangaRenderManifestFile(host, key).parent;
  yield mangaDramaManifestFile(host, key).parent;
}

Future<bool> hasLocalMangaProducts(AudioProductionHost host, String key) async {
  for (final Directory dir in _products(host, key)) {
    if (await dir.exists()) return true;
  }
  return false;
}

/// 用户确认后执行。复查卷状态，防止确认期间有新的登记或任务进入。
Future<void> manageMangaAudio(
  AudioProductionHost host,
  String key,
  MangaAudioAction action, {
  MangaVolumeBusy? Function(String)? checkBusy,
}) async {
  void check() {
    final MangaVolumeBusy? busy = checkBusy == null
        ? mangaVolumeBusyFor(host, key)
        : checkBusy(key);
    if (busy != null) throw MangaVolumeBusyException(key, busy);
  }

  check();
  await mangaAudioWriteGate.run(key, () async {
    check();
    final AudiobookRepository repository = AudiobookRepository(host.database);
    final Audiobook? row = await repository.registrationForBook(key);
    if (action == MangaAudioAction.unlink) {
      if (row == null || row.alignmentFormat != kMangaAlignmentFormat) return;
      await stopMangaVolumePlayback(host, key);
      await repository.deleteAudiobookIdentity(audiobookIdForBook(key));
      return;
    }
    if (row != null) throw MangaAudioStillRegisteredException(key);
    for (final Directory dir in _products(host, key)) {
      if (await FileSystemEntity.type(dir.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await dir.delete(recursive: true);
      }
    }
    final File ledger = ttsVoicingStoreFor(host).fileFor(key);
    if (await ledger.exists()) await ledger.delete();
  });
}
