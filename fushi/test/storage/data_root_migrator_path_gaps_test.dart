import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';

/// BUG-1174 ③：数据根迁移的作用域改写（库外的内置引擎 fast-resume `save_path`，
/// [DocumentsPathRebaser]）。库里存逻辑路径（第 3 批 D2），迁移不改写库，原先这里钉住的
/// 「漏改列 / Profile 快照退回 / 单事务回滚」几项随库改写一起消失：根换位置后按新根登记，
/// 库一个字节不改（`data_root_migrator_stored_path_test.dart`）。
///
/// 新根落在旧根内部时，`startsWith(oldRoot)` 判据会把路径改写两遍 → 作用域谓词收窄为
/// 「首段命中本次搬移的顶层项」，天然幂等。
void main() {
  test('③b 作用域谓词：首段不在白名单里的路径不参与改写', () {
    final DocumentsPathRebaser rebaser = DocumentsPathRebaser(
      oldRoot: '/home/u/Documents',
      newRoot: '/home/u/Documents/Hibiki/data',
      scopeTopLevelNames: AppPaths.fushiOwnedDocumentsEntries,
    );
    expect(
      rebaser.rebase('/home/u/Documents/audiobooks/a.mp3'),
      equals('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
    );
    // 已改写过的路径：首段是 Hibiki（不在白名单）→ 原样返回 = 幂等。
    expect(
      rebaser.rebase('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
      equals('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
    );
    // 用户自己的文件：不搬也不改。
    expect(
      rebaser.rebase('/home/u/Documents/thesis.docx'),
      equals('/home/u/Documents/thesis.docx'),
    );
    // 白名单项的前缀撞名不算命中（边界必须是分隔符）。
    expect(
      rebaser.rebase('/home/u/Documents/videos_backup/x.mkv'),
      equals('/home/u/Documents/videos_backup/x.mkv'),
    );
    // 大小写不敏感：hibikiExport 在 Windows 上会被搬走，路径必须一起改。
    expect(
      rebaser.rebase('/home/u/Documents/HibikiExport/card.jpg'),
      equals('/home/u/Documents/Hibiki/data/HibikiExport/card.jpg'),
    );
    // 根本体本身。
    expect(
      rebaser.rebase('/home/u/Documents'),
      equals('/home/u/Documents/Hibiki/data'),
    );
  });

  test('③c 整树搬移（无白名单）仍改写全部子路径', () {
    final DocumentsPathRebaser rebaser = DocumentsPathRebaser(
      oldRoot: '/old/documents',
      newRoot: '/new/documents',
      scopeTopLevelNames: null,
    );
    expect(
      rebaser.rebase('/old/documents/anything/deep/x'),
      equals('/new/documents/anything/deep/x'),
    );
    expect(rebaser.rebase('/elsewhere/x'), equals('/elsewhere/x'));
  });
}
