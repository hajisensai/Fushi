// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show CompilationUnit;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';

/// 复习集合的身份只从组合的 `srs.library` 解析（拍板台 design-srs-shared-library 方案 a，组合阶段 4）。
///
/// 组合模型下「激活配置的 uid」不再是复习库：没拆 `srs.library` 的组合都落共享库（它挂在默认组合
/// `srs_shared_uid` 指的那份配置上，可能根本不是激活配置），拆出独立库的组合才落自己的 uid。阶段 4 之前
/// 的代码到处拿 `profileUidOf(激活 id)` / `resolveActiveProfileUid()` 当集合身份——制卡、日界、远程复习、
/// 互联主机的复习库目录、替对端制卡——漏改一处就把卡写进一份复习页看不到的集合。
///
/// 所以这两个读口只许出现在下面登记过的**配置身份**用途里（AI 会话归属、背景图停放、配置分享 / 迁移 /
/// 采用对端 uid……），复习库一律经 `srs_library_resolver.dart`（`resolveSrsLibraryUid` 等）取。新增调用点
/// 要么改走解析器，要么在这里登记并写明它为什么是「配置」而不是「复习库」。
const Map<String, String> kProfileIdentityCallers = <String, String>{
  // 唯一的复习库解析入口：读全部配置的 uid 喂给引擎 `ComboSrsLibraries`，共享库待定时按迁移前语义取。
  'fushi/lib/src/profile/combo/srs_library_resolver.dart': '复习库解析器本身',
  'fushi/lib/src/profile/combo/combo_repository.dart': '组合引用（comboRef）记的是配置身份',
  'fushi/lib/src/profile/profile_repository.dart':
      '配置的分享 / 导入 / 迁移 comboRef / 设备本地偏好停放 / 删除级联，都是配置身份',
  'fushi/lib/src/ai/agent/ai_agent_controller.dart': 'AI 会话归属于配置',
  'fushi/lib/src/models/theme_notifier.dart': '页面背景图按配置停放',
  'packages/fushi_core/lib/src/database/database_ai_agent.part.dart':
      '定义 resolveActiveProfileUid；AI 会话归属回填',
  'packages/fushi_engine/lib/srs/srs_profile_link.dart':
      '采用对端 uid（铁律 E）改的是承载集合的那行 profiles 本身',
  'packages/fushi_engine/lib/srs/srs_profile_merge.dart':
      '同上：改写 profiles 行 uid 前核对它当前的 uid',
};

const List<String> _identityReaders = <String>[
  'profileUidOf',
  'resolveActiveProfileUid',
];

void main() {
  final String repo = p.normalize(p.absolute('..'));

  /// 全部 lib 源码里调了 [_identityReaders] 的文件（相对仓库根，`/` 分隔）→ 调用数。
  Map<String, int> scanCallers() {
    final Map<String, int> found = <String, int>{};
    final List<Directory> roots = <Directory>[
      Directory(p.join(repo, 'fushi', 'lib')),
      for (final Directory pkg in Directory(
        p.join(repo, 'packages'),
      ).listSync().whereType<Directory>())
        Directory(p.join(pkg.path, 'lib')),
    ];
    for (final Directory root in roots) {
      if (!root.existsSync()) continue;
      for (final File f in root.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
        final String text = f.readAsStringSync();
        if (!_identityReaders.any(text.contains)) continue;
        final CompilationUnit unit = DartSource(text).unit;
        int n = 0;
        for (final String name in _identityReaders) {
          n += callsNamed(unit, name).length;
        }
        if (n == 0) continue;
        found[p.relative(f.path, from: repo).replaceAll(r'\', '/')] = n;
      }
    }
    return found;
  }

  test('profileUidOf / resolveActiveProfileUid 只出现在登记过的配置身份用途里（复习库走解析器）', () {
    final Map<String, int> callers = scanCallers();
    final List<String> unregistered = <String>[
      for (final String f in callers.keys)
        if (!kProfileIdentityCallers.containsKey(f)) '$f（${callers[f]} 处）',
    ]..sort();
    expect(
      unregistered,
      isEmpty,
      reason:
          '这些文件拿配置 uid 读口取身份。要的是复习库就改走 '
          'srs_library_resolver.dart 的 resolveSrsLibraryUid / loadComboSrsLibraries；'
          '确是配置身份就登记进 kProfileIdentityCallers 并写明原因。',
    );
  });

  test('登记表没有过期条目（文件已不再调用读口就删掉那一行）', () {
    final Map<String, int> callers = scanCallers();
    final List<String> stale = <String>[
      for (final String f in kProfileIdentityCallers.keys)
        if (!callers.containsKey(f)) f,
    ];
    expect(stale, isEmpty);
  });
}
