import 'dart:io';

import 'package:test/test.dart';

/// 源码守卫（TODO-935 ①A）：「引用原文件（不复制）」只能在桌面生效，移动端零回归。
///
/// 移动端 file_picker 返回的是 app 缓存里的临时副本，引用即指向会被系统清掉的
/// 文件。故两个导入对话框里：
///   1. 引用开关只在 `isDesktopPlatform` 为真时渲染；
///   2. 真正跳过复制的判据必须 `&& isDesktopPlatform` 双重门控（即使 UI 漏判，
///      落库逻辑也不会在移动端走引用分支）。
///
/// 这条扫描守卫钉住门控不被回归删除，使「移动端仍复制」成为编译期可验的契约。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('audiobook_import_dialog 引用分支双重门控 isDesktopPlatform', () {
    final String src = read(
      'lib/src/media/audiobook/audiobook_import_dialog.dart',
    );
    expect(
      RegExp(r'_referenceOriginal\s*&&\s*isDesktopPlatform').hasMatch(src),
      isTrue,
      reason: '引用复制判据必须 && isDesktopPlatform，否则移动端会引用缓存临时副本',
    );
    expect(
      src.contains('if (isDesktopPlatform)'),
      isTrue,
      reason: '引用开关 UI 必须 isDesktopPlatform 门控（移动端隐藏）',
    );
  });

  test('book_import_dialog 引用分支双重门控 isDesktopPlatform', () {
    final String src = read('lib/src/media/audiobook/book_import_dialog.dart');
    expect(
      RegExp(r'_referenceOriginal\s*&&\s*isDesktopPlatform').hasMatch(src),
      isTrue,
      reason: '引用复制判据必须 && isDesktopPlatform，否则移动端会引用缓存临时副本',
    );
    expect(
      RegExp(
        r'if \(isDesktopPlatform\s*&&\s*_audioPaths\.isNotEmpty\)',
      ).hasMatch(src),
      isTrue,
      reason: '引用开关 UI 必须 isDesktopPlatform 门控（移动端隐藏）',
    );
  });

  test('删除有声书时引用的外部 audioRoot 不被递归删除', () {
    // 第 3 批 D3（BUG-5825）起删书路径不再自己递归删 audioRoot：持久目录与落在持久根里的
    // audioRoot 是行的受管文件，删行由触发器释放引用、唯一回收器 ManagedFileKeeper 删；引用
    // 导入的外部目录是 `fushi-ext:` 外部路径，账本从不登记，回收器就碰不到它。钉住三环：
    final RegExp recursiveDelete = RegExp(
      r'(?:delete|deleteSync)\(\s*recursive:\s*true',
    );
    // 1. host 删书只转交单一实现，自己不删盘。
    final String host = read(
      '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart',
    );
    expect(
      RegExp(
        r'AudiobookRepository\(_db\)\.deleteAudiobookIdentity\(',
      ).hasMatch(host),
      isTrue,
      reason:
          'host 的 deleteAudiobook 必须转交 AudiobookRepository.deleteAudiobookIdentity',
    );
    expect(
      recursiveDelete.hasMatch(host),
      isFalse,
      reason: 'host 有声书服务不得自己递归删目录（会删到引用导入的外部 audioRoot）',
    );
    // 2. 单一删除实现里没有递归删：原件删除只走显式登记清单（audiobookLocalFilePaths，
    //    逐文件、且只收持久根之外的用户原件）。
    final String repo = read(
      '../packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart',
    );
    final int start = repo.indexOf(
      'Future<LocalFileDeleteReport> deleteAudiobookIdentity(',
    );
    expect(start, isNonNegative, reason: 'deleteAudiobookIdentity 不见了');
    final int end = repo.indexOf('\n  }\n', start);
    expect(
      recursiveDelete.hasMatch(repo.substring(start, end)),
      isFalse,
      reason: 'deleteAudiobookIdentity 不得递归删目录：受管目录交给回收器，外部目录不删',
    );
    // 3. 账本只登记受管根上、落在列声明区域里的值；外部路径（引用导入）不入账，回收器
    //    永远删不到它（行为由 fushi_core d3_managed_files_test 的「外部路径不入队」钉住）。
    final String ledger = read(
      '../packages/fushi_core/lib/src/database/managed_file_ledger.dart',
    );
    expect(
      ledger.contains(
        'if (stored is! RootedPath || !kManagedFileRoots.contains(stored.root))',
      ),
      isTrue,
      reason: '账本必须只登记受管根上的 RootedPath，外部路径不入账',
    );
    expect(
      ledger.contains('!spec.areas.contains(area.id)'),
      isTrue,
      reason: '账本必须只登记落在列声明区域（有声书持久根）里的值',
    );
  });
}
