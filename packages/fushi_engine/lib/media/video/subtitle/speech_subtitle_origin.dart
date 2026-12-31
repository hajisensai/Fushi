/// 「这份字幕是不是 Fushi 语音识别出来的」的登记与判定（拍板台 `_U9NWFuIBo`：识别字幕制的
/// 卡可以自动打一个标签，方便以后把可能听错的句子筛出来）。
///
/// 按**内容**的 sha1 登记，不按路径：生成的字幕落在视频旁边或 app 字幕目录里，会被改名、
/// 搬走、拷成另一份、上传到互联主机再取回来，内容不变就一直认得。每条是
/// `<字幕目录>/.speech_recognized/<sha1>` 一个空文件（与
/// `subtitle_alignment_backup.dart` 同一种存法），写入互不冲突，也不受清识别缓存影响。
///
/// 写字幕的地方负责登记：识别产物本身、以及从它派生的另存档（调轴、拆双语、导出副本）。
/// 登记之前就生成好的字幕没有记录，由 `speech_subtitle_detection.dart` 认出来再补登记。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:path/path.dart' as p;

const String _originsDirName = '.speech_recognized';

/// 没有装数据目录的宿主（脱机工具）没有地方登记，也没有卡要打标签。
Future<Directory?> _originsDir() async => enginePaths is UninstalledEnginePaths
    ? null
    : Directory(
        p.join(
          (await enginePaths.videoSubtitlesDirectory()).path,
          _originsDirName,
        ),
      );

String _keyOf(List<int> bytes) => sha1.convert(bytes).toString();

/// 文件内容的登记名，边读边算：字幕文件多大由外面决定（互联上传、图形字幕），不整份进内存。
Future<String> _keyOfFile(String path) async =>
    (await sha1.bind(File(path).openRead()).first).toString();

Future<void> _record(String key) async {
  final Directory? dir = await _originsDir();
  if (dir == null) return;
  await dir.create(recursive: true);
  await File(p.join(dir.path, key)).writeAsBytes(const <int>[]);
}

Future<bool> _isRecorded(String key) async {
  final Directory? dir = await _originsDir();
  return dir != null && await File(p.join(dir.path, key)).exists();
}

/// 记下「内容是 [bytes] 的字幕是识别出来的」。
Future<void> recordSpeechSubtitleBytes(List<int> bytes) =>
    _record(_keyOf(bytes));

/// [recordSpeechSubtitleBytes] 的文本版（UTF-8，与写盘的编码一致）。
Future<void> recordSpeechSubtitleText(String text) =>
    recordSpeechSubtitleBytes(utf8.encode(text));

/// 记下 [path] 现在这份内容是识别出来的。
Future<void> recordSpeechSubtitleFile(String path) async =>
    _record(await _keyOfFile(path));

/// 内容是 [bytes] 的字幕登记过没有。
Future<bool> isSpeechSubtitleBytes(List<int> bytes) =>
    _isRecorded(_keyOf(bytes));

/// [path] 现在这份内容登记过没有。
Future<bool> isRecordedSpeechSubtitleFile(String path) async =>
    _isRecorded(await _keyOfFile(path));

/// [derived] 是由 [source] 改出来的（只动时间、只删行、换格式）：[source] 是识别出来的，
/// [derived] 就也是。
Future<void> inheritSpeechSubtitleOrigin({
  required List<int> source,
  required List<int> derived,
}) async {
  if (await isSpeechSubtitleBytes(source)) {
    await recordSpeechSubtitleBytes(derived);
  }
}
