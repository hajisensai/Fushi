/// 命令行 / MCP / AI 助手改头像时，换下来的图片不立刻删：移进 `avatar_undo/`，撤销时放回；
/// 过了 [kTtsCastAvatarUndoRetention] 才清掉（与书封面的撤销备份同一种命名与清理）。
///
/// 表情图不进选角表（文件名由头像名推出），所以它的撤销只能靠文件：记下写进去的内容摘要，
/// 撤销时现在的文件还是那一份才放回。
///
/// 与设计系统无关：只有文件。
library;

import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/entity_write_gate.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/metadata/undo_backup_retention.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart'
    show BookMood;

/// 换下来的头像图片留多久。
const Duration kTtsCastAvatarUndoRetention = Duration(days: 30);

/// 一次表情图改动的撤销凭据。
class TtsCastReactionChange {
  const TtsCastReactionChange({
    required this.avatar,
    required this.mood,
    this.digest,
    this.backup,
  });

  final String avatar;
  final BookMood mood;

  /// 写进去的内容摘要；null = 这次是移除。
  final String? digest;

  /// 原来那张在 `avatar_undo/` 里的名字；null = 原来没有。
  final String? backup;

  Map<String, Object?> toJson() => <String, Object?>{
    'avatar': avatar,
    'mood': mood.name,
    'digest': ?digest,
    'backup': ?backup,
  };

  static TtsCastReactionChange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? avatar = raw['avatar'];
    final BookMood? mood = BookMood.values.asNameMap()[raw['mood']];
    if (avatar is! String || mood == null) return null;
    return TtsCastReactionChange(
      avatar: avatar,
      mood: mood,
      digest: raw['digest'] as String?,
      backup: raw['backup'] as String?,
    );
  }
}

/// 头像目录 [dir] 里可撤销的文件改动。
class TtsCastAvatarRetention {
  TtsCastAvatarRetention(this.dir);

  final Directory dir;

  Directory get _undoDir => Directory(p.join(dir.parent.path, 'avatar_undo'));

  /// 同一张头像的文件一次只有一处在改（各调用方各自 new 本类，锁不跟实例走）。
  static final EntityWriteGate<String> _writes = EntityWriteGate<String>();

  Future<T> _locked<T>(String avatar, Future<T> Function() body) =>
      _writes.run(p.normalize(p.join(dir.absolute.path, avatar)), body);

  /// 留一份 [file] 的备份，返回备份名；[keep] 时原件不动（随后由新图原子替换），否则移走。
  Future<String> _backUp(File file, {bool keep = false}) async {
    await _undoDir.create(recursive: true);
    await pruneUndoBackups(
      _undoDir,
      cutoff: DateTime.now().subtract(kTtsCastAvatarUndoRetention),
      logTag: 'TtsCastAvatarRetention.prune',
    );
    final String name =
        '${DateTime.now().microsecondsSinceEpoch}_${p.basename(file.path)}';
    final String to = p.join(_undoDir.path, name);
    await (keep ? file.copy(to) : file.rename(to));
    return name;
  }

  /// 把不再用的头像 [avatars] 连同表情图移出头像目录，返回原文件名 → 备份名。正被占用、移不走
  /// 的留在原处：撤销时它本来就在。
  Future<Map<String, String>> retire(Iterable<String> avatars) async {
    final Map<String, String> moved = <String, String>{};
    for (final String avatar in avatars) {
      await _locked(avatar, () async {
        for (final File file in <File>[
          ?ttsCastAvatarFile(dir, avatar),
          ...ttsCastReactionFiles(dir, avatar).values,
        ]) {
          try {
            moved[p.basename(file.path)] = await _backUp(file);
          } on FileSystemException {
            continue;
          }
        }
      });
    }
    return moved;
  }

  /// [retired]（[retire] 的返回值）是否都还放得回去：没过期清掉。
  bool canRestore(Map<String, String> retired) => retired.entries.every(
    (MapEntry<String, String> e) =>
        ttsCastAvatarFile(dir, e.key) != null ||
        ttsCastAvatarFile(_undoDir, e.value) != null,
  );

  /// 把 [retired] 复制回头像目录，返回这次放进去的文件名。备份留着：选角表没能还原时
  /// [deleteFiles] 退掉放进去的，下次还能再撤销。
  Future<List<String>> restore(Map<String, String> retired) async {
    final List<String> placed = <String>[];
    for (final MapEntry<String, String> e in retired.entries) {
      if (ttsCastAvatarFile(dir, e.key) != null) continue;
      await ttsCastAvatarFile(
        _undoDir,
        e.value,
      )!.copy(p.join(dir.path, p.basename(e.key)));
      placed.add(e.key);
    }
    return placed;
  }

  Future<void> deleteFiles(Iterable<String> names) async {
    for (final String name in names) {
      await ttsCastAvatarFile(dir, name)?.delete();
    }
  }

  /// 给头像 [avatar] 换上表情图 [png]（null = 移除）；原来那张移进备份。头像已经不在、或要移除
  /// 而本来就没有时返回 null。
  Future<TtsCastReactionChange?> setReaction(
    String avatar,
    BookMood mood,
    Uint8List? png,
  ) => _locked(avatar, () async {
    if (ttsCastAvatarFile(dir, avatar) == null) return null;
    final String name = ttsCastReactionName(avatar, mood);
    final File? old = ttsCastAvatarFile(dir, name);
    if (png == null && old == null) return null;
    final String path = p.join(dir.path, name);
    final String? backup = old == null
        ? null
        : await _backUp(old, keep: png != null);
    if (png != null) {
      await MediaCoverService.applyCoverBytes(bytes: png, destPath: path);
    } else {
      await MediaCoverService.applyCoverRemoval(destPath: path);
    }
    return TtsCastReactionChange(
      avatar: avatar,
      mood: mood,
      digest: png == null ? null : '${sha256.convert(png)}',
      backup: backup,
    );
  });

  /// 退回 [change]；头像没了、表情图之后又被改过、备份已过期时什么都不动、返回 false。
  Future<bool> revertReaction(TtsCastReactionChange change) =>
      _locked(change.avatar, () async {
        if (ttsCastAvatarFile(dir, change.avatar) == null) return false;
        final String name = ttsCastReactionName(change.avatar, change.mood);
        final File? now = ttsCastAvatarFile(dir, name);
        final String? digest = now == null
            ? null
            : '${sha256.convert(await now.readAsBytes())}';
        if (digest != change.digest) return false;
        final String? backup = change.backup;
        final File? old = ttsCastAvatarFile(_undoDir, backup);
        if (backup != null && old == null) return false;
        final String path = p.join(dir.path, name);
        if (old != null) {
          await MediaCoverService.applyCoverFile(source: old, destPath: path);
          await old.delete();
        } else {
          await now?.delete();
          await MediaCoverService.applyCoverRemoval(destPath: path);
        }
        return true;
      });
}
