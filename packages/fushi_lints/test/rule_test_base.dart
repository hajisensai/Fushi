import 'package:analyzer/file_system/file_system.dart' show File;
import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
// 公开入口只导出 PackageBuilder，期望诊断的类型得从实现库拿（官方示例同样只写字面量列表）。
// ignore: implementation_imports
import 'package:analyzer_testing/src/analysis_rule/pub_package_resolution.dart'
    show ExpectedDiagnostic;

import 'package:test/test.dart' show group, test;

// ignore: implementation_imports
export 'package:analyzer_testing/src/analysis_rule/pub_package_resolution.dart'
    show ExpectedDiagnostic;

/// 一条规则用例：拿到已 setUp 的测试实例，做断言。
typedef RuleCase<T extends FushiRuleTest> = Future<void> Function(T t);

/// 把一组用例注册成普通 package:test 用例，每条用例一个新实例
/// （setUp → 用例 → tearDown）。
///
/// 不用官方示例里的 test_reflective_loader：它依赖 dart:mirrors，CI 的包测试
/// runner 走 `flutter test`，那里没有 mirrors。用例直接写成这张表里的闭包，
/// 不存在「写了方法却忘了登记」。
void defineRuleTests<T extends FushiRuleTest>(
  T Function() create,
  Map<String, RuleCase<T>> cases,
) {
  group('$T', () {
    for (final MapEntry<String, RuleCase<T>> c in cases.entries) {
      test(c.key, () async {
        final T t = create();
        t.setUp();
        try {
          await c.value(t);
        } finally {
          await t.tearDown();
        }
      });
    }
  });
}

/// 规则单测的公共底座：把测试包放在仓库同构的位置上（`/home/fushi`、
/// `/home/packages/<名字>`），让规则按真实的仓库相对路径判作用域与豁免。
abstract class FushiRuleTest extends AnalysisRuleTest {
  /// 测试包相对工作区根的目录，例如 `fushi` 或 `packages/fushi_engine`。
  String get packageDir => 'fushi';

  @override
  String get testPackageRootPath => '$workspaceRootPath/$packageDir';

  /// 在测试包里按包内路径（`lib/src/a.dart`）写一个文件，返回它的绝对路径。
  ///
  /// 原样写入、不像 `newFile` 那样按平台换行改写，这样期望偏移和
  /// `assertDiagnostics` 一样直接按 [content] 计算（分析在首次解析时才建上下文，
  /// 此前写入的文件都会被发现）。
  String writePackageFile(String inPackage, String content) {
    final String path = convertPath('$testPackageRootPath/$inPackage');
    resourceProvider.getFile(path).writeAsStringSync(content);
    return path;
  }

  /// [source] 里第 [occurrence] 处 [needle] 的违规诊断。
  ///
  /// [length] 给出时诊断只覆盖 [needle] 开头的这么多个字符（needle 用来定位）。
  ExpectedDiagnostic lintAt(
    String source,
    String needle, {
    int occurrence = 0,
    int? length,
  }) {
    int at = -1;
    for (int i = 0; i <= occurrence; i++) {
      at = source.indexOf(needle, at + 1);
      if (at < 0) {
        throw ArgumentError('"$needle" #$occurrence not found in source');
      }
    }
    return lint(at, length ?? needle.length);
  }

  /// [source] 里以 [prefix] 开头的那次调用（到配平的右括号为止）的违规诊断——多行
  /// 调用不必把整段原文抄进期望。
  ExpectedDiagnostic lintCall(String source, String prefix) {
    final int start = source.indexOf(prefix);
    if (start < 0) throw ArgumentError('"$prefix" not found in source');
    int depth = 0;
    for (int i = source.indexOf('(', start); i < source.length; i++) {
      final String c = source[i];
      if (c == '(') depth++;
      if (c == ')' && --depth == 0) return lint(start, i + 1 - start);
    }
    throw ArgumentError('unbalanced call after "$prefix"');
  }

  /// 文件头上的「豁免过期」诊断。
  ExpectedDiagnostic staleAllowance() =>
      lint(0, 0, name: '${rule.name}_stale_allowance');

  /// 给测试 SDK 补上规则要认、但 analyzer 自带的测试 SDK 里没有的 `dart:async` /
  /// `dart:convert` 声明（签名照抄真实 SDK）：`Future.timeout`、`FutureExtensions`
  /// （`onError` / `ignore`）、`runZoned` / `runZonedGuarded`、`jsonDecode`、
  /// `JsonCodec.decode`、`JsonDecoder.convert`。须在 `super.setUp()` 之后、首次解析
  /// 之前调（测试 SDK 在 setUp 里写成内存文件，首次解析时才读）。
  void patchSdkForAsyncAndJson() {
    _patchSdkUnit('async/async.dart', (String s) {
      const String anchor = 'Future<T> whenComplete(FutureOr<void> action());';
      return '${_replaceOnce(s, anchor, '$anchor\n\n'
          '  Future<T> timeout(Duration timeLimit, {FutureOr<T> onTimeout()?});')}\n'
          'extension FutureExtensions<T> on Future<T> {\n'
          '  Future<T> onError<E extends Object>(\n'
          '    FutureOr<T> handleError(E error, StackTrace stackTrace), {\n'
          '    bool test(E error)?,\n'
          '  }) => throw 0;\n'
          '  void ignore() {}\n'
          '}\n'
          'R? runZonedGuarded<R>(R body(), '
          'void onError(Object error, StackTrace stack), '
          '{Map<Object?, Object?>? zoneValues}) => throw 0;\n'
          'R runZoned<R>(R body(), '
          '{Map<Object?, Object?>? zoneValues, Function? onError}) => throw 0;\n';
    });
    _patchSdkUnit('convert/convert.dart', (String s) {
      final String withDecoder = _replaceOnce(
        s,
        'final class JsonDecoder extends Converter<String, Object?> {}',
        'final class JsonDecoder extends Converter<String, Object?> {\n'
            '  const JsonDecoder();\n'
            '  Object? convert(String input) => throw 0;\n'
            '}',
      );
      return '${_replaceOnce(withDecoder, 'final class JsonCodec {', 'final class JsonCodec {\n'
              '  Object? decode(String source) => throw 0;\n')}\n'
          'Object? jsonDecode(String source, '
          '{Object? reviver(Object? key, Object? value)?}) => throw 0;\n';
    });
  }

  /// 真实 SDK 的 `dart:collection` 扩展 `NullableIterableExtensions`（`nonNulls`），
  /// 由 `dart:core` 再导出——SDK 里声明在 `dart:core` 之外的扩展成员。
  void patchSdkForCollectionExtensions() {
    _patchSdkUnit(
      'collection/collection.dart',
      (String s) =>
          '$s\n'
          'extension NullableIterableExtensions<T extends Object> '
          'on Iterable<T?> {\n'
          '  Iterable<T> get nonNulls => throw 0;\n'
          '}\n',
    );
    _patchSdkUnit('core/core.dart', (String s) {
      const String anchor = "export 'dart:async' show Future, Stream;";
      return _replaceOnce(
        s,
        anchor,
        '$anchor\n'
        "export 'dart:collection' show NullableIterableExtensions;",
      );
    });
  }

  /// 测试 SDK 的 `dart:core` 没有 `StateError`：照真实 SDK 补一个（`extends Error`）。
  /// 调用时机同 [patchSdkForAsyncAndJson]。
  void patchSdkForStateError() {
    _patchSdkUnit(
      'core/core.dart',
      (String s) =>
          '$s\n'
          'class StateError extends Error {\n'
          '  StateError(this.message);\n'
          '  final String message;\n'
          '}\n',
    );
  }

  /// 测试 SDK 的 `Duration` 只有构造与 `compareTo`：照真实 SDK 补上整数读数
  /// `inMicroseconds` / `inMilliseconds` / `inSeconds`。调用时机同
  /// [patchSdkForAsyncAndJson]。
  void patchSdkForDuration() {
    _patchSdkUnit('core/core.dart', (String s) {
      const String anchor = '  int compareTo(Duration other) => 0;\n';
      return _replaceOnce(
        s,
        anchor,
        '$anchor'
        '  int get inMicroseconds => 0;\n'
        '  int get inMilliseconds => 0;\n'
        '  int get inSeconds => 0;\n',
      );
    });
  }

  /// 测试 SDK 的 `dart:core` 没有 `NoSuchMethodError` / `RangeError` / `Error.throwWithStackTrace`：
  /// 照真实 SDK 补上（`RangeError extends ArgumentError`，`throwWithStackTrace` 返回 `Never`）。
  /// 调用时机同 [patchSdkForAsyncAndJson]。
  void patchSdkForShapeErrors() {
    _patchSdkUnit('core/core.dart', (String s) {
      const String anchor =
          'static String safeToString(Object? object) => throw 0;';
      return '${_replaceOnce(s, anchor, '$anchor\n\n'
          '  static Never throwWithStackTrace(Object error, StackTrace stackTrace) =>\n'
          '      throw 0;')}\n'
          'class NoSuchMethodError extends Error {}\n'
          'class RangeError extends ArgumentError {\n'
          '  RangeError(dynamic message);\n'
          '}\n';
    });
  }

  static String _replaceOnce(String source, String anchor, String with_) {
    if (!source.contains(anchor)) {
      throw StateError('test SDK changed, anchor not found: $anchor');
    }
    return source.replaceFirst(anchor, with_);
  }

  void _patchSdkUnit(String unitPath, String Function(String source) edit) {
    final File file = resourceProvider.getFile(
      convertPath('/sdk/lib/$unitPath'),
    );
    file.writeAsStringSync(edit(file.readAsStringSync()));
  }
}
