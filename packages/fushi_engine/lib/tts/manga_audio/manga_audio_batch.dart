/// 漫画有声成品音频的批次暂存与原子发布（HBK-AUDIT-201 / 207，BUG-6319）。
///
/// 一次操作新出的音频与清单只写暂存文件（[mangaStagedFileName]，旧清单从不引用），
/// 绝不在逐句 / 逐段循环里原地覆写目标文件；全部出完、准备落盘时由
/// [MangaAudioBatch.publishAndCommit] 整批换上并执行提交回调（写清单 / 入库登记）：
/// - 目标已存在时先挪到备份名（[MangaAudioBatch.backupName]）；
/// - 换名或提交回调任一步失败时，把已换上的目标全部从备份还原（新增目标删掉），
///   旧清单与旧音频保持原样；
/// - 只有提交回调成功后才删掉备份；
/// - [MangaAudioBatch.discard] 只删本批还没发布的暂存文件，绝不碰目标文件。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart'
    show mangaStagedFileName;

/// 一次提交新出的音频 / 清单文件：目标文件名 → 暂存文件名（都相对 [directory]）。
class MangaAudioBatch {
  MangaAudioBatch(this.directory);

  final Directory directory;
  final Map<String, String> _staged = <String, String>{};

  /// 目标 [file] 的暂存文件（记进本批）；同一目标再出一次复用同一个暂存文件。
  File stage(String file) {
    final String staged = mangaStagedFileName(file);
    _staged[file] = staged;
    return File(p.join(directory.path, staged));
  }

  /// 收下别处已经出好的暂存文件（单句候选）。
  void adopt(String file, String staged) => _staged[file] = staged;

  /// 这一项没出成：删它的暂存文件、不再记在本批。
  Future<void> drop(String file) async {
    final String? staged = _staged.remove(file);
    if (staged == null) return;
    final File f = File(p.join(directory.path, staged));
    if (await f.exists()) await f.delete();
  }

  /// 本批的暂存文件都在吗（单句候选等用户定夺时可能被别的操作的清扫删掉）。
  Future<bool> allStaged() async {
    for (final String staged in _staged.values) {
      if (!await File(p.join(directory.path, staged)).exists()) return false;
    }
    return true;
  }

  /// 仅把暂存文件整批换到目标位置（无额外提交回调）。
  Future<void> publish() => publishAndCommit(_noopCommit);

  static Future<void> _noopCommit() async {}

  /// 暂存文件改名成目标文件并运行 [commit]，整批要么全成、要么全部回滚：
  /// - 先确认暂存文件都在，缺了（被别的操作清扫掉）就什么都不换、抛 [StateError]——
  ///   不能拿旧文件冒充新音频去配新的时长 / 文本；
  /// - 目标已存在（旧清单正引用）时先挪到备份名（[backupName]）再换上新文件；
  /// - 全部换上后执行 [commit]（写清单 / 数据库登记等）；
  /// - 换名或 [commit] 任一步失败，就把所有已换上的目标逐个删除并从备份还原、往外抛，
  ///   旧文件保持原样，没发布的暂存文件留给 [discard]；
  /// - 只有 [commit] 成功后才删掉备份（删不掉的不引用，下次清扫再删）。
  Future<void> publishAndCommit(Future<void> Function() commit) async {
    final List<MapEntry<String, String>> entries = _staged.entries.toList();
    if (!await allStaged()) {
      throw StateError('manga audio: staged file vanished before commit');
    }
    final List<({File target, File? backup, bool placed})> done =
        <({File target, File? backup, bool placed})>[];
    try {
      for (final MapEntry<String, String> e in entries) {
        final File target = File(p.join(directory.path, e.key));
        File? backup;
        if (await target.exists()) {
          backup = File(p.join(directory.path, backupName(e.key)));
          if (await backup.exists()) await backup.delete();
          await target.rename(backup.path);
        }
        done.add((target: target, backup: backup, placed: false));
        await File(p.join(directory.path, e.value)).rename(target.path);
        done[done.length - 1] = (target: target, backup: backup, placed: true);
      }
      await commit();
    } catch (_) {
      for (final ({File target, File? backup, bool placed}) d
          in done.reversed) {
        try {
          if (d.placed && await d.target.exists()) await d.target.delete();
          if (d.backup case final File b when await b.exists()) {
            await b.rename(d.target.path);
          }
        } on FileSystemException catch (err, stack) {
          engineLog.log('MangaAudioBatch.publishRollback', err, stack);
        }
      }
      rethrow;
    }
    _staged.clear();
    for (final ({File target, File? backup, bool placed}) d in done) {
      if (d.backup case final File b) {
        try {
          if (await b.exists()) await b.delete();
        } on FileSystemException catch (err, stack) {
          engineLog.log('MangaAudioBatch.publish', err, stack);
        }
      }
    }
  }

  /// 发布时目标文件的备份名（`p0b1.m4a` → `p0b1.prev.m4a`；清单从不引用）。
  static String backupName(String file) =>
      '${p.withoutExtension(file)}.prev${p.extension(file)}';

  /// 删掉本批还没发布的暂存文件（发布过的已不在表里）。
  Future<void> discard() async {
    for (final String staged in _staged.values.toList()) {
      final File f = File(p.join(directory.path, staged));
      if (await f.exists()) await f.delete();
    }
    _staged.clear();
  }
}
