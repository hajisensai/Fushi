/// TTS 朗读断点的唯一读写口（第 3 批 F5b，设计 §10.1 第 3 条）。
///
/// 存放在 `tts_resume_points`（每本书一行），取代 v182 的 `tts_resume_<bookKey>` 偏好键
/// （已退役，写它抛错）。断点不随 Profile：同一本书在本机只有一个读到哪。
library;

import 'package:fushi_core/fushi_core.dart';

/// 一本书的朗读断点：章节、该句在章内的匹配坐标起点、句内毫秒、音频缓存键。
final class TtsResumePoint {
  /// 见各字段。
  const TtsResumePoint({
    required this.section,
    required this.matchStart,
    required this.offsetMs,
    required this.audioKey,
  });

  /// 章节序号。
  final int section;

  /// 断点那句在章内的匹配坐标起点。
  final int matchStart;

  /// 句内毫秒。
  final int offsetMs;

  /// 断点那句的缓存键：只有恢复到同一份音频时 [offsetMs] 才有意义。
  final String audioKey;
}

/// 朗读断点的读写（见库文档）。
final class TtsResumeStore {
  /// 绑定到 [_db]。
  const TtsResumeStore(this._db);

  final FushiDatabase _db;

  /// [bookKey] 的断点；没读过 null。
  Future<TtsResumePoint?> load(String bookKey) async {
    final TtsResumePointRow? row = await _db.getTtsResumePoint(bookKey);
    if (row == null) return null;
    return TtsResumePoint(
      section: row.section,
      matchStart: row.matchStart,
      offsetMs: row.offsetMs,
      audioKey: row.audioKey,
    );
  }

  /// 记下 [bookKey] 的断点（整行覆盖）。
  Future<void> save(String bookKey, TtsResumePoint point) =>
      _db.setTtsResumePoint(
        bookKey: bookKey,
        section: point.section,
        matchStart: point.matchStart,
        offsetMs: point.offsetMs,
        audioKey: point.audioKey,
      );
}
