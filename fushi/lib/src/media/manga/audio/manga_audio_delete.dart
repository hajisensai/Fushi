/// 删除一卷漫画的有声版本（工作台「删除有声版本」与控制通道 `tts.manga.audio-delete`
/// 共用这一个实现）。
///
/// 删的是「成品」，不是用户做的标注工作：
/// - 登记：经单一身份删除口 [AudiobookRepository.deleteAudiobookIdentity] 删掉这一卷的
///   `audiobooks` 行与整组 cue（不手拼行删除）。只删本机、不写同步墓碑：漫画有声成品是
///   本机生成 / 导入的文件，别的设备上同一卷的成品是它们自己的；
/// - app 自己的成品目录：本机生成的 `<db>/manga_audio/<sha1>/` 与广播剧 / 动画音轨的
///   `<db>/manga_drama/<sha1>/`（清单、每句音频、静音缓存、待保留的候选），不论登记的
///   是哪一份——两份都是这一卷的有声版本，只删登记的那份会留下一份「看不见的」成品；
/// - 未配音账本（`ttsVoicingStoreFor`）：它记的是成品里哪几句是占位静音，成品没了它就
///   只会让制作台报出不存在的「未配音」句子；
/// - 外部导入的清单（[MangaAudioProductKind.external]）只取消登记，用户目录里的清单与
///   音频一个都不动。
///
/// 保留：演出稿、标注账本、角色表、声音指派（卷内与系列选角）、OCR，以及演出稿里
/// 「有声书音源」引用的别的书（[MangaAudioScript.audiobookSources] 是别的有声书，不是
/// 这一卷的成品）。重新生成即可再做出有声版本。
///
/// 时序：先拒绝忙卷（[mangaVolumeBusyFor]：标注 / 生成 / 导入导出包 / 匹配广播剧），
/// 再拿卷锁（[mangaAudioWriteGate]）后复查一次；锁内先停掉这一卷的播放（会话里还开着
/// 句文件，Windows 上删不掉；阅读器之后再点播放时查不到登记，回到现场朗读），再删行，
/// 最后删目录——库是唯一真相源，删完行这一卷就已经没有有声版本，目录删不掉（文件被
/// 占用）只记进结果，入口仍显示、可以再删一次。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart' show AudiobookRepository;
import 'package:fushi_core/fushi_core.dart'
    show AudiobookRow, audiobookIdForBook, rootRegistry;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show kMangaAlignmentFormat;

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show ttsVoicingStoreFor;
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show audiobookRowHasRegistration;
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

/// 一卷的「现在忙不忙」判据（默认 [mangaVolumeBusyFor]；测试注入）。
typedef MangaVolumeBusyCheck = MangaVolumeBusy? Function(String bookKey);

/// 删除有声版本的结果。
class MangaAudioDeletion {
  const MangaAudioDeletion({
    this.registered,
    this.externalManifest,
    this.deletedDirs = const <String>[],
    this.failedDirs = const <String>[],
  });

  /// 删前登记的是哪一种成品；null = 删前没有登记。
  final MangaAudioProductKind? registered;

  /// 登记的是外部导入的清单时它的路径（只取消了登记，文件留在原处）。
  final String? externalManifest;

  /// 删掉的 app 自己的成品目录（绝对路径）。
  final List<String> deletedDirs;

  /// 没删掉的成品目录（文件被占用等）；登记已经删了，入口仍在，可以再删一次。
  final List<String> failedDirs;

  /// 这次有没有删掉任何东西。
  bool get changed => registered != null || deletedDirs.isNotEmpty;
}

/// [bookKey] 这一卷 app 自己的成品目录（本机生成、广播剧 / 动画音轨）。
List<Directory> mangaAudioOwnedProductDirs(
  AudioProductionHost host,
  String bookKey,
) => <Directory>[
  mangaRenderManifestFile(host, bookKey).parent,
  mangaDramaManifestFile(host, bookKey).parent,
];

/// [bookKey] 有没有可删的有声版本：登记了漫画有声成品，或磁盘上还有 app 自己的成品
/// 目录（生成了没登记、上次删目录没删掉）。工作台据此显示「删除有声版本」。
Future<bool> mangaHasAudioVersion(
  AudioProductionHost host,
  String bookKey,
) async {
  final AudiobookRow? row = await host.database.getAudiobookByBookKey(bookKey);
  if (row != null && row.alignmentFormat == kMangaAlignmentFormat) return true;
  for (final Directory dir in mangaAudioOwnedProductDirs(host, bookKey)) {
    if (await dir.exists()) return true;
  }
  return false;
}

/// 删除 [bookKey] 这一卷的有声版本（范围与时序见文件头）。这一卷忙时抛
/// [MangaVolumeBusyException]，什么都不删。没有可删的东西时返回
/// [MangaAudioDeletion.changed] 为 false 的结果（幂等）。[busy] / [stopPlayback] 缺省取
/// 应用里的装配（[mangaVolumeBusyFor] / 有声书会话），控制通道传它自己注入的那份。
Future<MangaAudioDeletion> deleteMangaAudioVersion(
  AudioProductionHost host,
  String bookKey, {
  MangaVolumeBusyCheck? busy,
  Future<void> Function(List<String> bookKeys)? stopPlayback,
}) async {
  final MangaVolumeBusyCheck busyOf =
      busy ?? (String key) => mangaVolumeBusyFor(host, key);
  void refuseIfBusy() {
    final MangaVolumeBusy? reason = busyOf(bookKey);
    if (reason != null) throw MangaVolumeBusyException(bookKey, reason);
  }

  refuseIfBusy();
  return mangaAudioWriteGate.run(bookKey, () async {
    refuseIfBusy();
    final AudiobookRow? row = await host.database.getAudiobookByBookKey(
      bookKey,
    );
    final bool registeredManga =
        row != null && row.alignmentFormat == kMangaAlignmentFormat;
    MangaAudioProductKind? registered;
    String? externalManifest;
    if (registeredManga && audiobookRowHasRegistration(row)) {
      final MangaAudioEditTarget target = MangaAudioEditTarget.forManifest(
        host,
        bookKey,
        File(rootRegistry.localPathOrEmpty(row.alignmentPath)),
      );
      registered = target.kind;
      if (target.isExternal) externalManifest = target.manifestFile.path;
    }

    // 句文件还开在播放会话里时删不掉（Windows），也不能让会话接着播已删的成品。
    await (stopPlayback ??
        host.audiobookHost.audiobookSession.stopIfPlayingAny)(<String>[
      bookKey,
    ]);
    if (registeredManga) {
      await AudiobookRepository(
        host.database,
      ).deleteAudiobookIdentity(audiobookIdForBook(bookKey));
    }

    final List<String> deleted = <String>[];
    final List<String> failed = <String>[];
    for (final Directory dir in mangaAudioOwnedProductDirs(host, bookKey)) {
      if (!await dir.exists()) continue;
      try {
        await dir.delete(recursive: true);
        deleted.add(dir.path);
      } on FileSystemException {
        failed.add(dir.path);
      }
    }
    // 成品没了，账本里的「占位静音」也就不存在了。
    final File ledger = ttsVoicingStoreFor(host).fileFor(bookKey);
    if (await ledger.exists()) await ledger.delete();

    return MangaAudioDeletion(
      registered: registered,
      externalManifest: externalManifest,
      deletedDirs: deleted,
      failedDirs: failed,
    );
  });
}
