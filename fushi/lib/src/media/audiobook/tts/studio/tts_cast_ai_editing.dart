/// AI 正在逐块改某本书的选角表（标注说话人、判定人名指代）时占住这本书：有声书包的导入会整份
/// 换掉选角表，两边交错写会把旧标注混进导入的选角表。导入 / 导出的占用判据
/// （`audiobookPackageBusy`）查 [ttsCastAiEditing]；反方向由 [runTtsCastAiEdit] 开始前查包任务。
library;

import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';

/// 正在被 AI 改选角表的书（bookKey；同一本可能有两处在跑，逐个计数）。
final List<String> _editing = <String>[];

bool ttsCastAiEditing(String bookKey) => _editing.contains(bookKey);

/// 这本书正在导入 / 导出有声书包，AI 不能改它的选角表。
class TtsCastPackageBusy implements Exception {
  const TtsCastPackageBusy();

  @override
  String toString() => 'TtsCastPackageBusy';
}

/// 占住 [bookKey] 跑 [body]；书正在导入 / 导出时抛 [TtsCastPackageBusy]。判据与占用在同一个
/// 同步段里。
Future<T> runTtsCastAiEdit<T>(
  String bookKey,
  Future<T> Function() body, {
  MangaAudioPackageTasks? packages,
}) async {
  if ((packages ?? MangaAudioPackageTasks.instance).claimingVolume(bookKey) !=
      null) {
    throw const TtsCastPackageBusy();
  }
  _editing.add(bookKey);
  try {
    return await body();
  } finally {
    _editing.remove(bookKey);
  }
}
