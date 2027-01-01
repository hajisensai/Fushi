import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'helpers/backup_merge_source.dart';
import 'temp_dir_cleanup.dart';

void main() {
  test('合并导入备份里的 TXT 书：分卷目录与章节写法原样带过来', () async {
    const String toc =
        '[{"title":"第一卷","href":"section-1.xhtml",'
        '"children":[{"title":"第1章","href":"section-2.xhtml"}]}]';
    const String rule = '{"format":"custom","pattern":"^第.章"}';
    Future<(FushiDatabase, Directory)> open() async {
      final Directory dir = await Directory.systemTemp.createTemp('txt_rule_');
      return (FushiDatabase(dir.path), dir);
    }

    final (FushiDatabase src, Directory srcDir) = await open();
    addTearDown(() => cleanupTempDir(srcDir));
    await src.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'k',
        title: 'k',
        epubPath: 'k.epub',
        extractDir: StoredPath.external('/fake/k'),
        chapterCount: 2,
        chaptersJson: '[]',
        tocJson: const Value<String?>(toc),
        textChapterRule: const Value<String?>(rule),
        importedAt: 1,
      ),
    );
    await src.close();

    final (FushiDatabase target, Directory targetDir) = await open();
    addTearDown(() async {
      await target.close();
      await cleanupTempDir(targetDir);
    });
    final String file = p
        .join(srcDir.path, 'fushi.db')
        .replaceAll(r'\', '/')
        .replaceAll("'", "''");
    await target.customStatement("ATTACH DATABASE '$file' AS mergesrc");
    addTearDown(() => target.customStatement('DETACH DATABASE mergesrc'));
    await BackupMergeEngine(
      BackupMergeTarget(target),
      source: await mergeSourceOf(target),
    ).merge();

    final EpubBookRow merged = (await target.getEpubBook('k'))!;
    expect(merged.tocJson, toc);
    expect(merged.textChapterRule, rule);
  });
}
