import 'package:fushi_lints/src/rules/manga_chapter_navigation_boundary.dart';

import 'rule_test_base.dart';

/// 账里登记了 `outside_boundary:_loadOnlineBookFromShelf` 两处的文件。
const String _allowed =
    'lib/src/media/manga/reader/page/manga_chapter_loader.dart';

/// `lib/test.dart`（assertDiagnostics 的默认文件）用的导入头。
const String _imports = '''
import 'dart:async';

import 'src/media/manga/library/online_manga_library_service.dart';
import 'src/media/manga/reader/manga_chapter_navigation_guard.dart';

// 导入都得有人用，否则 unused_import 混进期望。
Completer<void>? keepAsync;
Object keepGuard() => guardMangaChapterNavigation;
''';

/// 阅读器库的骨架：章节装载器（原语 `openShelfChapter`）与自带边界的换章。
const String _reader = '''
import 'dart:async';

import '../library/online_manga_library_service.dart';
import 'manga_chapter_navigation_guard.dart';

Completer<void>? keepAsync;

Object keepState() => MangaChapterLoader();

class MangaChapterLoader {
  final OnlineMangaLibraryService service = OnlineMangaLibraryService();
  bool get mounted => true;

  Future<void> openShelfChapter(int index) async {}

  Future<void> keep() => _switchToChapter(0);

  Future<void> _switchToChapter(int index) async {
    try {
      await service.selectChapter(chapterKey: 'k');
      await openShelfChapter(index);
    } on Exception catch (error, stack) {
      reportMangaChapterNavigationFailure(
        'switchChapter',
        error,
        stack,
        mounted: mounted,
      );
    }
  }
''';

({String src, String path}) _readerFile(
  MangaChapterNavigationBoundaryTest t,
  String members, {
  String inPackage = 'lib/src/media/manga/reader/reader_lib.dart',
}) {
  // 骨架的相对导入按 `lib/src/media/manga/reader/` 写；放进它的子目录（装载器在
  // `reader/page/`）时逐级补 `../`。
  final int depth =
      inPackage.split('/').length -
      'lib/src/media/manga/reader/x.dart'.split('/').length;
  final String up = '../' * depth;
  final String reader = _reader
      .replaceFirst("import '../library/", "import '$up../library/")
      .replaceFirst(
        "import 'manga_chapter_navigation_guard.dart'",
        "import '${up}manga_chapter_navigation_guard.dart'",
      );
  final String src = '$reader$members}\n';
  return (src: src, path: t.writePackageFile(inPackage, src));
}

typedef _T = MangaChapterNavigationBoundaryTest;

void main() {
  defineRuleTests<_T>(_T.new, <String, RuleCase<_T>>{
    'fireAndForget_reported': (_T t) async {
      const String src =
          '''
$_imports
void a(OnlineMangaLibraryService s) {
  unawaited(s.selectChapter(chapterKey: 'k'));
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
      ]);
    },
    'handedToGuard_clean': (_T t) async {
      // 箭头体、await、return、Unguarded 方法的 tear-off 直接作实参、前缀导入的 guard、文档注释里的引用。
      final ({String src, String path}) r = _readerFile(t, '''

  /// 继续阅读：[OnlineMangaLibraryService.selectChapter] 再 [openShelfChapter]。
  Future<void> continueReading() => guardMangaChapterNavigation(
    'continue',
    () => service.selectChapter(chapterKey: 'k'),
    mounted: () => mounted,
  );

  Future<void> reopen() => guardMangaChapterNavigation('reopen', () async {
    await openShelfChapter(1);
  }, mounted: () => mounted);

  Future<void> reselect() => guardMangaChapterNavigation('reselect', () {
    return service.selectChapter(chapterKey: 'k');
  }, mounted: () => mounted);

  Future<void> adjacent() => guardMangaChapterNavigation(
    'adjacent',
    _adjacentUnguarded,
    mounted: () => mounted,
  );

  Future<void> _adjacentUnguarded() async {
    await service.selectChapter(chapterKey: 'k');
    await openShelfChapter(2);
  }
''');
      await t.assertNoDiagnosticsInFile(r.path);
    },
    'prefixImportedGuard_clean': (_T t) async {
      const String src = '''
import 'src/media/manga/library/online_manga_library_service.dart' as lib;
import 'src/media/manga/reader/manga_chapter_navigation_guard.dart' as nav;

Future<void> a(lib.OnlineMangaLibraryService s) =>
    nav.guardMangaChapterNavigation(
      'x',
      () => s.selectChapter(chapterKey: 'k'),
      mounted: () => true,
    );
''';
      await t.assertNoDiagnostics(src);
    },
    'guardClosureNotAwaiting_reported': (_T t) async {
      // guard 实参里的闭包没 await：Future 的失败离开了边界。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s) =>
    guardMangaChapterNavigation('x', () async {
      unawaited(s.selectChapter(chapterKey: 'k'));
    }, mounted: () => true);
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
      ]);
    },
    'tryWithoutAwait_or_closureStoredInTry_reported': (_T t) async {
      const String src =
          '''
$_imports
Future<void> Function()? later;

void a(OnlineMangaLibraryService s) {
  try {
    unawaited(s.selectChapter(chapterKey: 'k'));
    later = () => s.selectChapter(chapterKey: 'k');
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
        t.lintAt(src, 'selectChapter', occurrence: 1),
      ]);
    },
    'tryCatchNotReporting_reported': (_T t) async {
      // 只记日志、report 后 rethrow、只接具体类型：都不算边界。
      const String src =
          '''
$_imports
void log(Object e) {}

Future<void> a(OnlineMangaLibraryService s) async {
  try {
    await s.selectChapter(chapterKey: 'a');
  } on Exception catch (error) {
    log(error);
  }
  try {
    await s.selectChapter(chapterKey: 'b');
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
    rethrow;
  }
  try {
    await s.selectChapter(chapterKey: 'c');
  } on FormatException catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
        t.lintAt(src, 'selectChapter', occurrence: 1),
        t.lintAt(src, 'selectChapter', occurrence: 2),
      ]);
    },
    'tryCatchReporting_clean': (_T t) async {
      // 每个子句都呈现；条件表达式的两支都直接在 await 下；内层 try-finally 不截断。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s, bool c) async {
  try {
    try {
      await s.selectChapter(chapterKey: 'a');
      await (c
          ? s.selectChapter(chapterKey: 'b')
          : (s.selectChapter(chapterKey: 'c')));
    } finally {
      keepAsync = null;
    }
  } on FormatException catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  } catch (error, stack) {
    if (error is Exception) {
      reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
    }
  }
}
''';
      await t.assertNoDiagnostics(src);
    },
    'tryEarlierClauseSwallowsOrRethrows_reported': (_T t) async {
      // 前一个子句静默吞 / 再抛：那一类失败到不了后面的呈现。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s) async {
  try {
    await s.selectChapter(chapterKey: 'a');
  } on FormatException {
    return;
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
  try {
    await s.selectChapter(chapterKey: 'b');
  } on FormatException {
    rethrow;
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('b', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
        t.lintAt(src, 'selectChapter', occurrence: 1),
      ]);
    },
    'innerTrySwallows_outerReports_reported': (_T t) async {
      // 只认最内层带 catch 的 try：内层空吞，外层的呈现收不到。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s) async {
  try {
    try {
      await s.selectChapter(chapterKey: 'a');
    } on Exception {
      // 吞掉
    }
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
      ]);
    },
    'returnInsideTry_reported': (_T t) async {
      // async 函数在 try 里 return 一个 Future：它的失败不进本函数的 catch。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s) async {
  try {
    // 分析器自己的提示与规则无关，这里只看规则。
    // ignore: unawaited_return_in_try_block
    return s.selectChapter(chapterKey: 'a');
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
      ]);
    },
    'conditionalInCondition_notAwaited_reported': (_T t) async {
      // 只有分支本身直接在 await 下才算；条件里的子表达式不算（Future 类型对不上 bool，原语
      // 不会直接当条件，这里取它在条件里参与比较的形态）。
      const String src =
          '''
$_imports
Future<void> a(OnlineMangaLibraryService s) async {
  try {
    await ((s.selectChapter(chapterKey: 'a') == keepAsync) ? null : null);
  } on Exception catch (error, stack) {
    reportMangaChapterNavigationFailure('a', error, stack, mounted: true);
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 0),
      ]);
    },
    'topLevelUnguarded_calledDirectly_reported': (_T t) async {
      // 顶层的 ...Unguarded 函数体照样豁免，但引用它的地方必须交给 guard。
      const String src =
          '''
$_imports
Future<void> openUnguarded(OnlineMangaLibraryService s) =>
    s.selectChapter(chapterKey: 'k');

void a(OnlineMangaLibraryService s) {
  unawaited(openUnguarded(s));
}

Future<void> b(OnlineMangaLibraryService s) =>
    guardMangaChapterNavigation('b', () => openUnguarded(s), mounted: () => true);
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'openUnguarded', occurrence: 1),
      ]);
    },
    'unguardedInAnotherLibrary_reported': (_T t) async {
      t.writePackageFile('lib/src/other/steps.dart', '''
import '../media/manga/library/online_manga_library_service.dart';

Future<void> selectUnguarded(OnlineMangaLibraryService s) async {
  await s.selectChapter(chapterKey: 'k');
}
''');
      const String src = '''
import 'dart:async';

import 'src/media/manga/library/online_manga_library_service.dart';
import 'src/other/steps.dart';

void a(OnlineMangaLibraryService s) {
  unawaited(selectUnguarded(s));
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectUnguarded'),
      ]);
    },
    'overriddenSelectChapter_reported': (_T t) async {
      const String src =
          '''
$_imports
class CachedService extends OnlineMangaLibraryService {
  @override
  Future<void> selectChapter({required String chapterKey}) async {}
}

void a(CachedService s) {
  unawaited(s.selectChapter(chapterKey: 'k'));
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'selectChapter', occurrence: 1),
      ]);
    },
    'sameNamesElsewhere_clean': (_T t) async {
      // 别的类上同名的方法不是原语（按解析出的元素认）。
      final String path = t.writePackageFile('lib/src/other.dart', '''
import 'dart:async';

class Playlist {
  Future<void> selectChapter({required String chapterKey}) async {}
  Future<void> openShelfChapter(int index) async {}

  void onTap() {
    unawaited(selectChapter(chapterKey: 'k'));
    unawaited(openShelfChapter(1));
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exactCount_clean': (_T t) async {
      final ({String src, String path}) r = _readerFile(t, '''

  Future<void> _loadOnlineBookFromShelf() async {
    try {
      await service.selectChapter(chapterKey: 'k');
      await openShelfChapter(0);
    } on Exception catch (error) {
      presentLoadFailure(error);
    }
  }

  Future<void> load() => _loadOnlineBookFromShelf();

  void presentLoadFailure(Object error) {}
''', inPackage: _allowed);
      await t.assertNoDiagnosticsInFile(r.path);
    },
    'allowance_exceeded_reportsAll': (_T t) async {
      final ({String src, String path}) r = _readerFile(t, '''

  Future<void> _loadOnlineBookFromShelf() async {
    try {
      await service.selectChapter(chapterKey: 'k');
      await openShelfChapter(0);
      await openShelfChapter(1);
    } on Exception catch (error) {
      presentLoadFailure(error);
    }
  }

  Future<void> load() => _loadOnlineBookFromShelf();

  void presentLoadFailure(Object error) {}
''', inPackage: _allowed);
      await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
        t.lintAt(r.src, 'selectChapter', occurrence: 1),
        t.lintAt(r.src, 'openShelfChapter', occurrence: 2),
        t.lintAt(r.src, 'openShelfChapter', occurrence: 3),
      ]);
    },
    'allowance_unused_isStale': (_T t) async {
      final ({String src, String path}) r = _readerFile(
        t,
        '',
        inPackage: _allowed,
      );
      await t.assertDiagnosticsInFile(r.path, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
  });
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

void reportMangaChapterNavigationFailure(
  String operation,
  Exception error,
  StackTrace stack, {
  required bool mounted,
}) {}
''',
    );
  }
}
