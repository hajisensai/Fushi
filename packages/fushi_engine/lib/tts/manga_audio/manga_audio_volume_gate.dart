/// 宿主对「一卷漫画的有声产物现在谁在用」的回答。演出稿 / 账本 / 成品的读写闸与任务表
/// 都在宿主（app 的标注、生成、导入导出、广播剧任务），引擎的来源扫描要就地换掉这一卷的
/// 页表时经它互斥（`manga_audio_page_update.dart`，BUG-6339）。
library;

import 'package:fushi_core/entity_write_gate.dart';

abstract interface class MangaAudioVolumeGate {
  /// 这一卷正忙在什么上（标注 / 生成 / 导入 / 导出……的短码）；不忙为 null。同步回答：
  /// 引擎拿到 null 的同一刻就占住这一卷，中间不留空档。
  String? busyReason(String bookKey);

  /// 放开这一卷成品文件的占用（停掉正在播的它）：接下来要给音频改名。
  Future<void> releaseFiles(String bookKey);

  /// 在这一卷的读写闸里跑 [body]，与同一卷的手工编辑、登记、撤销排队。
  Future<T> serialize<T>(String bookKey, Future<T> Function() body);
}

/// 宿主没有漫画有声的制作任务（无头服务端、单测）：没有人会忙，只把同一卷的换页排队。
final class SoleMangaAudioVolumeGate implements MangaAudioVolumeGate {
  SoleMangaAudioVolumeGate();

  static final EntityWriteGate<String> _gate = EntityWriteGate<String>();

  @override
  String? busyReason(String bookKey) => null;

  @override
  Future<void> releaseFiles(String bookKey) async {}

  @override
  Future<T> serialize<T>(String bookKey, Future<T> Function() body) =>
      _gate.run(bookKey, body);
}
