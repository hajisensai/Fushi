/// 有长任务正在逐步改某本书的选角表（AI 标注说话人、判定人名指代，补回未配音句子）时占住
/// 这本书：
///
/// - 有声书包的导入会整份换掉选角表，两边交错写会把旧标注混进导入的选角表。导入 / 导出的
///   占用判据（`audiobookPackageBusy`）查 [ttsCastAiEditing]；反方向由 [runTtsCastAiEdit]
///   开始前查包任务。
/// - 制作开始时读一次选角表：标到一半就开始会用残缺的分配念。制作队列的准入判据
///   （`ttsRenderAdmissionCode`）同样查 [ttsCastAiEditing]。
/// - 同一本书同时只有一处在改：两处并行标会各问一遍 AI、互相覆盖；补回要逐句合成很久，
///   期间起标注或制作，收尾时就排不上「重做受影响的章」。
library;

import 'dart:async';

import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';

/// 正在被改选角表的书（bookKey → 占用原因码）。
final Map<String, String> _editing = <String, String>{};

bool ttsCastAiEditing(String bookKey) => _editing.containsKey(bookKey);

/// 占着 [bookKey] 选角表的是谁（[kTtsCastEditingCode] / [kTtsCastBackfillingCode]）；
/// null = 没人占。
String? ttsCastEditingCode(String bookKey) => _editing[bookKey];

/// 占用原因码：书正在导入 / 导出有声书包、另一处 AI 正在改它的选角表、正在补回它没配上音
/// 的句子。
const String kTtsCastPackageBusyCode = 'package_busy';
const String kTtsCastEditingCode = 'cast_editing';
const String kTtsCastBackfillingCode = 'cast_backfilling';

/// 不能开始标注的另一个原因：这本书的制作任务还在排队，它开始时会读到标了一半的选角表
/// （已经在跑的任务开始时读过了，不受影响）。
const String kTtsCastRenderQueuedCode = 'render_queued';

/// [bookKey] 的选角表现在为什么不能改（[kTtsCastPackageBusyCode] /
/// [kTtsCastEditingCode] / [kTtsCastBackfillingCode]）；null = 可以。
String? ttsCastEditBlocker(String bookKey, {MangaAudioPackageTasks? packages}) {
  if ((packages ?? MangaAudioPackageTasks.instance).claimingVolume(bookKey) !=
      null) {
    return kTtsCastPackageBusyCode;
  }
  return ttsCastEditingCode(bookKey);
}

/// 这本书的选角表现在不能由 AI 改（[code] = [ttsCastEditBlocker] 的原因码）。
class TtsCastEditBlocked implements Exception {
  const TtsCastEditBlocked(this.code);

  final String code;

  @override
  String toString() => 'TtsCastEditBlocked($code)';
}

/// 占住 [bookKey] 跑 [body]（[occupancy] = 占用期间别处看到的原因码）；被占着时抛
/// [TtsCastEditBlocked]。判据与占用在同一个同步段里。
Future<T> runTtsCastAiEdit<T>(
  String bookKey,
  Future<T> Function() body, {
  String occupancy = kTtsCastEditingCode,
  MangaAudioPackageTasks? packages,
}) async {
  final String? blocked = ttsCastEditBlocker(bookKey, packages: packages);
  if (blocked != null) throw TtsCastEditBlocked(blocked);
  _editing[bookKey] = occupancy;
  try {
    return await body();
  } finally {
    _editing.remove(bookKey);
  }
}

final StreamController<String> _externalEdits =
    StreamController<String>.broadcast();

/// 制作台页面之外（命令行 / MCP / AI 助手，含撤销）改过选角表或系列声音的书；开着的
/// 制作台据此重读。
Stream<String> get ttsCastExternalEdits => _externalEdits.stream;

void notifyTtsCastExternalEdit(String bookKey) => _externalEdits.add(bookKey);
