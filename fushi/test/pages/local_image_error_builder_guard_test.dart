// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        Argument,
        ArgumentList,
        Expression,
        InstanceCreationExpression,
        MethodInvocation,
        NamedArgument,
        PrefixedIdentifier,
        SimpleIdentifier;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';
import '../helpers/source_guard.dart';

List<Expression> _positionalArgs(ArgumentList list) => <Expression>[
  for (final Argument a in list.arguments)
    if (a is! NamedArgument) a.argumentExpression,
];

/// `Name(...)`，含带 import 前缀的 `m.Name(...)`（未解析时是带接收者的调用）。
bool _isBareNamedCall(Expression expr, String name) => switch (expr) {
  MethodInvocation() =>
    expr.methodName.name == name &&
        (isBareCall(expr) || receiverOf(expr) is SimpleIdentifier),
  InstanceCreationExpression() =>
    constructedNameOf(expr) == (type: name, constructor: null),
  _ => false,
};

ArgumentList? _argsOf(Expression expr) => switch (expr) {
  MethodInvocation() => expr.argumentList,
  InstanceCreationExpression() => expr.argumentList,
  _ => null,
};

bool _isImageFileCall(Expression expr) => switch (expr) {
  MethodInvocation() =>
    expr.methodName.name == 'file' &&
        switch (chainReceiverOf(expr)) {
          SimpleIdentifier(name: final String cls) => cls == 'Image',
          PrefixedIdentifier(:final SimpleIdentifier identifier) =>
            identifier.name == 'Image',
          _ => false,
        },
  InstanceCreationExpression() =>
    constructedNameOf(expr) == (type: 'Image', constructor: 'file'),
  _ => false,
};

bool _isFileImageProvider(
  Expression? expr, {
  required bool allowResizedHelper,
}) {
  if (expr == null) return false;
  final Expression u = expr.unParenthesized;
  if (_isBareNamedCall(u, 'FileImage')) return true;
  if (allowResizedHelper && _isBareNamedCall(u, 'resizedFileImage')) {
    return true;
  }
  if (_isBareNamedCall(u, 'ResizeImage')) {
    final ArgumentList? args = _argsOf(u);
    if (args == null) return false;
    final List<Expression> positional = _positionalArgs(args);
    return positional.isNotEmpty &&
        _isBareNamedCall(positional.first.unParenthesized, 'FileImage');
  }
  return false;
}

/// BUG-2496：本地图片渲染点必须自带解码失败兜底。
///
/// 错误日志里那两条同毫秒的 `resolving an image codec / Invalid image data`（栈只到
/// `FileImage._loadAsync`）来自**没有任何 onError 监听者**的 `ImageStreamCompleter`：
/// 只有这种情况框架才走 `FlutterError.reportError`。写侧入口已拒收坏文件，但磁盘上
/// 历史坏文件与外部改动的文件仍会进来，渲染层不能靠「文件一定是好的」活着。
///
/// 守的是三种**裸**形态——它们没有别的兜底层（`CoverAspectProbe` / `PortraitCoverImage`
/// / `LandscapeCoverImage` / `FadeInImage(imageErrorBuilder:)` / `ShelfFileCover` 这些
/// 包装组件自己接 onError，不在扫描面内）：
/// 1. `Image.file(`；
/// 2. `Image(image: FileImage(` / `Image(image: ResizeImage(FileImage(`；
/// 3. `precacheImage(FileImage(`（不传 `onError` 时它自己 `FlutterError.reportError`）。
///
/// 每处调用的整个实参文本（括号配平）里必须出现 `errorBuilder:`（1/2）或
/// `onError:`（3）。范围用 `listSync(recursive: true)` 扫 `lib/` 全树，新文件自动进
/// 扫描面。
///
/// 已知例外：`crop_image_dialog_page.dart` 把 provider 交给第三方 `CropImage`，那个
/// 组件从不把传入的 `Image` 挂进树，`errorBuilder` 在那里是死代码——它的兜底是对话框
/// 自己在同一 completer 上挂带 `onError` 的 `ImageStreamListener`，本守卫第二条单独钉。
void main() {
  test(
    'lib/ 下每个裸 Image.file / Image(image: FileImage) 带 errorBuilder、precacheImage(FileImage) 带 onError',
    () {
      const List<String> needles = <String>[
        'Image.file',
        'FileImage',
        'resizedFileImage',
      ];
      final List<String> offenders = <String>[];
      int hits = 0;
      for (final SourceFile f in dartSourcesUnder('lib')) {
        if (!mentionsAny(f.masked, needles)) continue;
        for (final Expression expr in nodesOf<Expression>(f.unit)) {
          String? requiredParam;
          if (_isImageFileCall(expr)) {
            requiredParam = 'errorBuilder';
          } else if (_isBareNamedCall(expr, 'Image') &&
              _isFileImageProvider(
                namedArgumentOf(expr, 'image'),
                allowResizedHelper: true,
              )) {
            requiredParam = 'errorBuilder';
          } else if (expr is MethodInvocation &&
              expr.methodName.name == 'precacheImage') {
            final List<Expression> positional = _positionalArgs(
              expr.argumentList,
            );
            if (positional.isNotEmpty &&
                _isFileImageProvider(
                  positional.first,
                  allowResizedHelper: false,
                )) {
              requiredParam = 'onError';
            }
          }
          if (requiredParam == null) continue;
          hits++;
          if (namedArgumentOf(expr, requiredParam) == null) {
            final int line = f.unit.lineInfo
                .getLocation(expr.offset)
                .lineNumber;
            offenders.add('${f.path}:$line');
          }
        }
      }
      // 防守卫塌成空集：仓里至少有这些已知调用点。
      expect(
        hits,
        greaterThanOrEqualTo(8),
        reason: '扫描面异常（命中太少），先核对 lib/ 路径与 AST 判据',
      );
      expect(
        offenders,
        isEmpty,
        reason:
            '这些本地图片渲染/预热点没有兜底，坏文件解码失败会变成 '
            'FlutterError.reportError（BUG-2496）：\n${offenders.join('\n')}',
      );
    },
  );

  test('CropImageDialogPage 自己在 completer 上挂带 onError 的监听者', () {
    final String src = File(
      'lib/src/pages/implementations/crop_image_dialog_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String code = maskComments(src);
    expect(
      RegExp(
        r'ImageStreamListener\([\s\S]*?onError:\s*_onDecodeError',
      ).hasMatch(code),
      isTrue,
      reason: 'CropImage 不渲染传入的 Image，兜底只能靠对话框自己的 onError 监听者',
    );
    expect(code, contains('.addListener(_decodeListener)'));
    expect(code, contains('removeListener(_decodeListener)'));
    expect(
      code,
      contains("logDiagnostic(\n      'CropImageDialogPage.coverDecode'"),
      reason: '坏文件仍要留诊断痕迹',
    );
  });

  test('main.dart 的 FlutterError.onError 把 silent 错误分流到 logDiagnostic', () {
    final String src = File(
      'lib/app_main.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    // 钩子由四个入口共用的 installTopLevelErrorHooks 赋值（只读拒绝先吸收），主界面的
    // 处理体是交给它的 onFlutterError。
    final int install = src.indexOf('installTopLevelErrorHooks(');
    expect(install, isNonNegative, reason: '必须装 FlutterError.onError');
    final int at = src.indexOf(
      'onFlutterError: (FlutterErrorDetails details) {',
      install,
    );
    expect(at, isNonNegative, reason: '必须给安装器交 onFlutterError');
    final String body = balancedBlockFrom(src, at, what: 'onFlutterError');
    final String code = maskComments(body);
    // 分流判据是框架自己打的 `details.silent`，不是消息字符串清单。
    expect(
      RegExp(
        r'if\s*\(\s*details\.silent\s*\)\s*\{[\s\S]*?ErrorLogService\.instance\.logDiagnostic\(',
      ).hasMatch(code),
      isTrue,
      reason:
          'silent（图片解码失败等框架标非致命）的错误须走 logDiagnostic，'
          '不当致命、不同步 flush',
    );
    expect(
      code,
      contains('ErrorLogService.instance.logFatal('),
      reason: '非 silent 的仍是致命级同步落盘，不能顺手一起降级',
    );
  });
}
