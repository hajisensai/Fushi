import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/pubspec_lock.dart';

/// BUG-3321：Windows 选文件夹后几秒整个 app 0xC0000005 崩溃的源码守卫。
///
/// 根因在 file_picker 8.3.7 的 `getDirectoryPath()`：它在平台线程上用 win32 5.x
/// 的 COM 包装类，而这些包装类构造时自带 `Finalizer` 自动 `Release`。结果
/// `IShellItem` 被手动 `release()` 一次、Finalizer 再 release 一次，对话框最终
/// 释放时 `CFileOpenSave::_ClearResults` 读到已释放的 item（用户两份 dump 栈一致；
/// PageHeap 下旧实现必崩在 `IUnknown._finalizer → _release`，新实现不崩）。
///
/// 修复落在整文件覆盖补丁 `ci/patches/hosted/file_picker-<版本>/`，这里咬住三点：
/// ① 补丁目录版本 = lock 里的 file_picker 版本（升级后补丁会被静默跳过，bug 回归）；
/// ② 对话框跑在后台 isolate，不在平台线程上模态阻塞；
/// ③ 每个 COM 包装对象创建即 `detach()`，并且都有显式 `release()`。
void main() {
  final String repo = Directory(_fushiDir()).parent.path;
  final String lockedVersion = PubspecLock.ofRepo(
    repo,
  ).versionOf('file_picker');
  final String overlayPath =
      '$repo/ci/patches/hosted/file_picker-$lockedVersion/lib/src/windows/'
      'file_picker_windows.dart';

  test('locked file_picker version still has the Windows overlay', () {
    expect(
      File(overlayPath).existsSync(),
      isTrue,
      reason:
          'file_picker 升到 $lockedVersion 后没有对应的覆盖补丁：'
          'getDirectoryPath 的 COM 双重 Release（BUG-3321）会原样回来',
    );
  });

  test('getDirectoryPath runs the dialog off the platform thread', () {
    final DartSource src = DartSource.file(overlayPath);
    final String body = src.bodyCode('getDirectoryPath');
    expect(
      src.declaration('pickDirectorySync').offset,
      greaterThan(src.declaration('getDirectoryPath').offset),
    );
    expect(body, contains('Isolate.run('));
    expect(body, isNot(contains('CoInitializeEx')));
    expect(body, isNot(contains('.show(')));
  });

  test('every COM wrapper is detached from its finalizer and released', () {
    final DartSource src = DartSource.file(overlayPath);
    final List<FunctionBody> scopes = <FunctionBody>[
      src.body('pickDirectorySync'),
      src.body('_showDirectoryDialog'),
      src.body('dialogStartFolder'),
    ];
    final List<Expression> wrappers = <Expression>[
      for (final FunctionBody scope in scopes)
        for (final Expression call in <Expression>[
          ...callsNamed(scope, 'IShellItem'),
          ...nodesOf<MethodInvocation>(scope).where(
            (MethodInvocation m) =>
                m.methodName.name == 'createInstance' &&
                receiverOf(m)?.toSource() == 'FileOpenDialog',
          ),
        ])
          call,
    ];
    expect(wrappers, isNotEmpty);
    for (final Expression w in wrappers) {
      final AstNode? parent = w.parent;
      final bool detached =
          parent is CascadeExpression &&
          receiverOf(parent) == w &&
          parent.cascadeSections.any(
            (Expression s) =>
                s is MethodInvocation && s.methodName.name == 'detach',
          );
      expect(
        detached,
        isTrue,
        reason:
            '${w.toSource()} 必须立刻 ..detach()，否则 win32 的 Finalizer 会再 Release 一次',
      );
    }
    final int releaseCount = scopes.fold<int>(
      0,
      (int sum, FunctionBody scope) =>
          sum +
          nodesOf<MethodInvocation>(scope)
              .where((MethodInvocation m) => m.methodName.name == 'release')
              .length,
    );
    expect(
      releaseCount,
      wrappers.length,
      reason: '每个 detach 掉的包装对象都要且只要显式 release 一次',
    );
    expect(scopes.map(src.code).join('\n'), contains('CoUninitialize()'));
  });

  // BUG-6363：起始目录不存在时 SHCreateItemFromParsingName 报 0x80070002，对话框整个
  // 不弹。起始目录必须先经 dialogStartFolder 退到存在的上级，不能把调用方原样传进去。
  test('the start folder goes through dialogStartFolder, never raw', () {
    final DartSource src = DartSource.file(overlayPath);
    final String dialog = src.bodyCode('_showDirectoryDialog');
    expect(dialog, contains('dialogStartFolder(initialDirectory)'));
    expect(dialog, isNot(contains('TEXT(initialDirectory)')));
    expect(
      src.declarationCode('dialogStartFolder'),
      contains('static String? dialogStartFolder(String? '),
    );
  });
}

String _fushiDir() {
  final Directory cwd = Directory.current;
  if (File('${cwd.path}/pubspec.yaml').existsSync() &&
      Directory('${cwd.path}/windows/runner').existsSync()) {
    return cwd.path;
  }
  return '${cwd.path}/fushi';
}
