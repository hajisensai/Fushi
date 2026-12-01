import 'package:fushi_lints/src/rules/manga_chapter_navigation_boundary.dart';

import 'rule_test_base.dart';

/// 账里登记了 `outside_boundary:goToChapter` 一处的文件。
const String _allowed = 'lib/src/media/manga/reader/manga_fushi_page.dart';

/// 阅读器库的骨架：状态类（私有原语）、库服务、导航边界。
const String _prelude = '''
import 'dart:async';

import '../library/online_manga_library_service.dart';
import 'manga_chapter_navigation_guard.dart';

Completer<void>? keepAsync;

// 私有状态类同样得有人用。
Object keepState() => _MangaFushiPageState();

class _MangaFushiPageState {
  final OnlineMangaLibraryService service = OnlineMangaLibraryService();
  bool get mounted => true;

  Future<void> _openShelfChapter(int index) async {}

  Future<void> _switchToChapter(int index) async {
    try {
      await service.selectChapter(chapterKey: 'k');
      await _openShelfChapter(index);
    } on Exception catch (error) {
      report(error);
    }
  }

  void report(Object error) {}

  // 骨架里的私有成员与 import 都得有人用，否则 unused_* 诊断混进期望。
  Object keepGuard() => guardMangaChapterNavigation;

  void keep() {
    try {
      unawaited(_switchToChapter(0));
    } catch (_) {}
  }
''';

/// 在阅读器库路径（不是账里登记的那个文件）写一份「骨架 + [members] + 收尾」，返回源码与路径。
({String src, String path}) _reader(
  MangaChapterNavigationBoundaryTest t,
  String members, {
  String inPackage = 'lib/src/media/manga/reader/reader_lib.dart',
}) {
  final String src = '$_prelude$members}\n';
  return (src: src, path: t.writePackageFile(inPackage, src));
}

void main() {
  defineRuleTests<MangaChapterNavigationBoundaryTest>(
    MangaChapterNavigationBoundaryTest.new,
    <String, RuleCase<MangaChapterNavigationBoundaryTest>>{
      'fireAndForgetSelectChapter_reported':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  void continueSourceReading() {
    unawaited(service.selectChapter(chapterKey: 'k'));
  }
''');
            await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
              t.lintAt(r.src, 'selectChapter', occurrence: 1),
            ]);
          },
      'closureAndTearOff_reported':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  void Function() onTap() => () => unawaited(_switchToChapter(1));

  Future<void> Function(int) tearOff() => _switchToChapter;
''');
            await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
              t.lintAt(r.src, '_switchToChapter', occurrence: 2),
              t.lintAt(r.src, '_switchToChapter', occurrence: 3),
            ]);
          },
      'tryCatchingOnlySpecificType_reported':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  Future<void> load() async {
    try {
      await _openShelfChapter(1);
    } on FormatException {
      return;
    }
  }
''');
            await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
              t.lintAt(r.src, '_openShelfChapter', occurrence: 2),
            ]);
          },
      'tryCatchingException_clean':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  Future<void> load() async {
    try {
      await _openShelfChapter(1);
    } on FormatException {
      return;
    } on Exception catch (error) {
      report(error);
    }
  }

  Future<void> loadAll() async {
    try {
      await service.selectChapter(chapterKey: 'k');
    } catch (error) {
      report(error);
    }
  }
''');
            await t.assertNoDiagnosticsInFile(r.path);
          },
      'insideGuard_and_unguardedViaGuard_clean':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  Future<void> continueSourceReading() => guardMangaChapterNavigation(
    'continue',
    () => service.selectChapter(chapterKey: 'k'),
    mounted: () => mounted,
  );

  Future<void> goToAdjacent() => guardMangaChapterNavigation(
    'adjacent',
    _goToAdjacentUnguarded,
    mounted: () => mounted,
  );

  Future<void> _goToAdjacentUnguarded() async {
    await _switchToChapter(2);
  }
''');
            await t.assertNoDiagnosticsInFile(r.path);
          },
      'unguardedCalledDirectly_reported':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  void onTap() {
    unawaited(_goToAdjacentUnguarded());
  }

  Future<void> _goToAdjacentUnguarded() async {
    await _switchToChapter(2);
  }
''');
            await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
              t.lintAt(r.src, '_goToAdjacentUnguarded'),
            ]);
          },
      'prefixImportedGuard_clean_inheritedSelectChapter_reported':
          (MangaChapterNavigationBoundaryTest t) async {
            // 前缀导入的边界照样认；子类继承来的 selectChapter 解析到的还是原语。
            const String src = '''
import 'dart:async';

import 'src/media/manga/library/online_manga_library_service.dart' as lib;
import 'src/media/manga/reader/manga_chapter_navigation_guard.dart' as nav;

class CachedService extends lib.OnlineMangaLibraryService {}

Future<void> guarded(lib.OnlineMangaLibraryService s) =>
    nav.guardMangaChapterNavigation(
      'x',
      () => s.selectChapter(chapterKey: 'k'),
      mounted: () => true,
    );

void bare(CachedService s) {
  unawaited(s.selectChapter(chapterKey: 'k'));
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'selectChapter', occurrence: 1),
            ]);
          },
      'sameNamesElsewhere_clean': (MangaChapterNavigationBoundaryTest t) async {
        // 别的类上同名的方法不是原语（按解析出的元素认）。
        final String path = t.writePackageFile('lib/src/other.dart', '''
import 'dart:async';

class Playlist {
  Future<void> selectChapter({required String chapterKey}) async {}
  Future<void> _switchToChapter(int index) async {}

  void onTap() {
    unawaited(selectChapter(chapterKey: 'k'));
    unawaited(_switchToChapter(1));
  }
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  Future<bool> goToChapter(int index) async {
    await _switchToChapter(index);
    return true;
  }
''', inPackage: _allowed);
            await t.assertNoDiagnosticsInFile(r.path);
          },
      'allowance_exceeded_reportsAll':
          (MangaChapterNavigationBoundaryTest t) async {
            final ({String src, String path}) r = _reader(t, '''

  Future<bool> goToChapter(int index) async {
    await _switchToChapter(index);
    await _switchToChapter(index);
    return true;
  }
''', inPackage: _allowed);
            await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
              t.lintAt(r.src, '_switchToChapter', occurrence: 2),
              t.lintAt(r.src, '_switchToChapter', occurrence: 3),
            ]);
          },
      'allowance_unused_isStale': (MangaChapterNavigationBoundaryTest t) async {
        final ({String src, String path}) r = _reader(t, '''

  Future<bool> goToChapter(int index) async => true;
''', inPackage: _allowed);
        await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
}

class MangaChapterNavigationBoundaryTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = MangaChapterNavigationBoundaryRule();
    super.setUp();
    writePackageFile(
      'lib/src/media/manga/library/online_manga_library_service.dart',
      '''
class OnlineMangaLibraryService {
  Future<void> selectChapter({required String chapterKey}) async {}
}
''',
    );
    writePackageFile(
      'lib/src/media/manga/reader/manga_chapter_navigation_guard.dart',
      '''
Future<void> guardMangaChapterNavigation(
  String operation,
  Future<void> Function() body, {
  required bool Function() mounted,
}) async {
  try {
    await body();
  } on Exception {
    return;
  }
}
''',
    );
  }
}
