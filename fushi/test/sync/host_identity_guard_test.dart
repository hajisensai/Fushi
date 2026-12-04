// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

/// 批 3 B5：互联 host 身份只有一个口径（`HostIdentity`，
/// `packages/fushi_engine/lib/sync/host_identity.dart`）。
///
/// 此前各处自造身份：`remoteDictionaryHostIdOf` 的 `hostId ?? url`、视频遥控封面缓存
/// 与远端书来源各写一份「hostId，没有就用地址」、基线作用域又一份按凭据认领，十来处
/// 直接拿行上的 `.hostId` 比较判「是不是同一台 host」——同一台老 host 在不同子系统里是
/// 不同的键，被认领的老地址在这些地方又不算那台 host。这里把这类写法收死：
///
/// 扫 `fushi/lib` 与 `packages/*/lib` 的手写 Dart（生成文件除外，注释行不算），凡是拿
/// `.hostId` 做比较（`==` / `!=`，左右两侧）、判空、`??` 兜底、`!` 强解、`?.` 链式读的行
/// 都算一处，**按文件精确计数**对照 [_allowed]（棘轮）：多了 = 新写了自造身份，红；
/// 少了 = 白名单没跟着收紧，也红（把数改小）。判「是哪台 host」一律
/// `HostIdentity.of` / `HostIdentityBook.identityOf`，判「这行带没带 hostId」用
/// `HostIdentity.ownHostIdOf`。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

final List<RegExp> _patterns = <RegExp>[
  // `x.hostId ==` / `!=` / `??` / `!` / `?.`
  RegExp(r'\.hostId\s*(==|!=|\?\?|\?\.|!(?!=))'),
  // `== x.hostId` / `!= x?.hostId`
  RegExp(r'(==|!=)\s*[A-Za-z_][A-Za-z0-9_.?]*\.hostId\b'),
  // `hostId ?? 别的`：拿别的值顶 hostId。
  RegExp(r'\bhostId\s*\?\?'),
];

bool _hit(String line) => _patterns.any((RegExp r) => r.hasMatch(line));

const String _home = 'packages/fushi_engine/lib/sync/host_identity.dart';

/// 允许的 `.hostId` 比较，按类：
///
/// - **已是 hostId 的别的类型**：远端词典目录行 / 列、`VideoRemoteTarget`（只为
///   `HostIdIdentity` 造）、配对目标的已解析 hostId、AI provider 配置、音乐插件引用——
///   它们存的就是已判定的 host 键，不是 `FushiClientUrl` 行标签。
/// - **配对写入层改写行标签**：`interconnect_peer_addresses` / `interconnect_link_pairing`
///   / 设置页的「地址归属」闸门，读写的正是行上记的 hostId（学地址、并组、锚点认领、
///   ping 核对），身份层就建在这些标签之上。
/// - `copyWith` 的 `hostId ?? this.hostId`。
const Map<String, ({int count, String why})> _allowed =
    <String, ({int count, String why})>{
      'fushi/lib/src/models/dictionary_repository.dart': (
        count: 2,
        why: '远端词典目录行的 hostId 列（已是身份键）',
      ),
      'fushi/lib/src/pages/implementations/dictionary_dialog_page.dart': (
        count: 1,
        why: '远端词典目录行的 hostId 列（已是身份键）',
      ),
      'fushi/lib/src/pages/implementations/dictionary_manager_panels.dart': (
        count: 2,
        why: '远端词典目录行的 hostId 列（已是身份键）',
      ),
      'fushi/lib/src/pages/implementations/home_video_page.dart': (
        count: 1,
        why: 'VideoRemoteTarget.hostId（只为 HostIdIdentity 造）',
      ),
      'fushi/lib/src/pages/implementations/music/music_plugin_pages.dart': (
        count: 1,
        why: '音乐插件 hostRef，不是互联配对行',
      ),
      'fushi/lib/src/pages/implementations/srs/srs_deck_home_paired.dart': (
        count: 1,
        why: '已解析的配对目标 hostId',
      ),
      'fushi/lib/src/profile/remote_dictionary_profile_meta.dart': (
        count: 1,
        why: '远端词典 profile 元数据列（已是身份键）',
      ),
      'fushi/lib/src/sync/interconnect_link_pairing.dart': (
        count: 1,
        why: '配对链接并组闸门：比较行标签与链接自带 hostId',
      ),
      'fushi/lib/src/sync/interconnect_peer_addresses.dart': (
        count: 7,
        why: '配对写入层：学地址 / 并组 / 锚点认领 / ping 核对读写行标签',
      ),
      'fushi/lib/src/sync/remote_dictionary_catalog_service.dart': (
        count: 1,
        why: '远端词典目录行的 hostId 列（已是身份键）',
      ),
      'fushi/lib/src/sync/sync_repository.dart': (
        count: 1,
        why: 'FushiClientUrl.copyWith 的 hostId ?? this.hostId',
      ),
      'fushi/lib/src/sync/sync_settings_schema/interconnect.part.dart': (
        count: 1,
        why: '地址归属闸门：冲突行必带行标签 hostId',
      ),
      'packages/fushi_engine/lib/ai/ai_provider_config.dart': (
        count: 1,
        why: 'AI provider 配置相等比较（已存的 hostId）',
      ),
    };

List<Directory> _roots(Directory repo) => <Directory>[
  Directory(p.join(repo.path, 'fushi', 'lib')),
  for (final FileSystemEntity e in Directory(
    p.join(repo.path, 'packages'),
  ).listSync())
    if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
      Directory(p.join(e.path, 'lib')),
];

bool _generated(String path) =>
    path.endsWith('.g.dart') ||
    path.endsWith('.freezed.dart') ||
    path.endsWith('.mocks.dart');

void main() {
  test('hostId 比较 / 判空 / 兜底只在登记过的地方、数目不增不减', () {
    final Directory repo = Directory.current.parent;
    expect(
      File(p.join(repo.path, _home)).existsSync(),
      isTrue,
      reason: '测试要从 fushi/ 目录跑',
    );
    final Map<String, List<String>> hits = <String, List<String>>{};
    int scanned = 0;
    for (final Directory root in _roots(repo)) {
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart') || _generated(e.path)) {
          continue;
        }
        final String rel = p
            .relative(e.path, from: repo.path)
            .replaceAll(r'\', '/');
        if (rel == _home) continue;
        scanned++;
        // 注释掩成等长空白，行号不变。
        final List<String> lines = maskComments(
          e.readAsStringSync(),
        ).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (_hit(line)) {
            (hits[rel] ??= <String>[]).add('$rel:${i + 1}: ${line.trim()}');
          }
        }
      }
    }
    expect(scanned, greaterThan(100), reason: '扫描范围不对');
    final List<String> problems = <String>[];
    for (final MapEntry<String, List<String>> e in hits.entries) {
      final int allowed = _allowed[e.key]?.count ?? 0;
      if (e.value.length > allowed) {
        problems.add(
          '${e.key}: ${e.value.length} 处 > 白名单 $allowed\n'
          '  ${e.value.join('\n  ')}',
        );
      }
    }
    for (final MapEntry<String, ({int count, String why})> e
        in _allowed.entries) {
      final int actual = hits[e.key]?.length ?? 0;
      if (actual < e.value.count) {
        problems.add('${e.key}: 白名单 ${e.value.count} > 实际 $actual，把数改小');
      }
    }
    expect(
      problems,
      isEmpty,
      reason:
          '判「是哪台 host」只经 HostIdentity.of / HostIdentityBook.identityOf'
          '（判这行带没带 hostId 用 HostIdentity.ownHostIdOf），不在调用点拿行上的 '
          'hostId 比较或拿 URL 顶 hostId：\n${problems.join('\n')}',
    );
  });

  test('守卫的正则认得出各种写法、放过声明与传参', () {
    expect(_hit('final String id = u.hostId ?? u.url;'), isTrue);
    expect(_hit('if (row.hostId == null) return;'), isTrue);
    expect(_hit('if (u.hostId != hostId) continue;'), isTrue);
    expect(_hit('if (hostId == other.hostId) x;'), isTrue);
    expect(_hit('id: owner.hostId!,'), isTrue);
    expect(_hit('final int? n = r.hostId?.length;'), isTrue);
    expect(_hit('if (hostId == null) return;'), isFalse);
    expect(
      _hit('final String? hostId = HostIdentity.ownHostIdOf(u);'),
      isFalse,
    );
    expect(_hit('f(hostId: identity.hostId);'), isFalse);
    expect(_hit('if (a.hostId != b) x;'), isTrue);
  });
}
